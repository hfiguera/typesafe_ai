defmodule TypeSafe.Connection do
  @moduledoc false
  alias TypeSafe.Config

  # These are the VM's fingerprints of the loaded BEAMs. Application versions
  # can stay unchanged on a hot load. HPAX can change independently of Mint.
  def generation(%Mint.HTTP2{encode_table: %table{}}),
    do: {Mint.HTTP2.module_info(:md5), table.module_info(:md5)}

  def generation(%Mint.HTTP1{}), do: Mint.HTTP1.module_info(:md5)
  def generation(_unknown), do: :unknown

  # A hot load can land *inside* Mint, e.g. between reading a HEADERS frame
  # and decoding it with HPAX. Only recover if the socket's layout is now
  # incompatible. Keep the original exception and stack for ordinary failures.
  def run(conn, operation) do
    operation.(conn)
  rescue
    error ->
      if compatible?(conn), do: reraise(error, __STACKTRACE__), else: :stale
  end

  # Mint embeds HPAX.new(4096) in its compiled struct defaults. After an
  # HPAX-only upgrade even a brand-new socket can start with stale tables.
  # Only refresh pristine defaults on the passive connector handoff, before
  # the first request. An active connection must be retired instead.
  def prepare_fresh(%Mint.HTTP2{encode_table: table, decode_table: table} = conn) do
    if not current_layout?(table) and table == struct(Mint.HTTP2).encode_table do
      fresh = table.__struct__.new(table.protocol_max_table_size, table.huffman_encoding)
      %{conn | encode_table: fresh, decode_table: fresh}
    else
      conn
    end
  end

  def prepare_fresh(conn), do: conn

  # Mint 1.10 only starts parsing HTTP/1 responses at :eof. For our fixed
  # Content-Length uploads that transition writes no bytes. Start the parser
  # on early data and keep the writer available for informational responses.
  # Newer Mint already installs the reader when it sends the headers.
  def stream(conn, message) do
    case legacy_upload(conn, message) do
      nil ->
        Mint.HTTP.stream(conn, message)

      ref ->
        {:ok, reader} = Mint.HTTP.stream_request_body(conn, ref, :eof)
        reader |> Mint.HTTP.put_private(:typesafe_writer, conn) |> Mint.HTTP.stream(message)
    end
  end

  defp legacy_upload(
         %Mint.HTTP1{
           socket: socket,
           request: nil,
           streaming_request: %{state: {:stream_request, :identity}, ref: ref}
         },
         {tag, socket, bytes}
       )
       when tag in [:tcp, :ssl] and is_binary(bytes),
       do: ref

  defp legacy_upload(_, _), do: nil

  def body_window(conn, ref) do
    writer = Mint.HTTP.get_private(conn, :typesafe_writer, conn)
    Mint.HTTP.request_body_window(writer, ref)
  end

  def stream_body(conn, ref, data) do
    case Mint.HTTP.get_private(conn, :typesafe_writer) do
      nil ->
        Mint.HTTP.stream_request_body(conn, ref, data)

      _writer when data == :eof ->
        # The response parser was already started. Do not enqueue it twice.
        {:ok, Mint.HTTP.delete_private(conn, :typesafe_writer)}

      writer ->
        with {:ok, writer} <- Mint.HTTP.stream_request_body(writer, ref, data) do
          {:ok, Mint.HTTP.put_private(conn, :typesafe_writer, writer)}
        end
    end
  end

  # Compare layouts only when connecting or when the loaded code changes.
  # Never try to rebuild a peer's compression table.
  def compatible?(%Mint.HTTP2{} = conn) do
    current_layout?(conn) and current_layout?(conn.encode_table) and
      current_layout?(conn.decode_table)
  end

  def compatible?(%Mint.HTTP1{} = conn), do: current_layout?(conn)
  def compatible?(_unknown), do: false

  defp current_layout?(%module{} = value) do
    current = struct(module)

    map_size(current) == map_size(value) and
      Enum.all?(Map.keys(current), &Map.has_key?(value, &1))
  end

  # Mint.HTTP.close/1 itself needs the new HTTP/2 fields to send GOAWAY.
  def discard(conn, config) do
    socket = Mint.HTTP.get_socket(conn)
    if config.uri.scheme == "https", do: :ssl.close(socket, 0), else: :gen_tcp.close(socket)
  end

  @spec start(struct(), pid()) :: {pid(), reference()}
  def start(config, owner) do
    spawn_monitor(fn ->
      result = connect(config, owner)
      send(owner, {:typesafe_connected, self(), result})
    end)
  end

  defp connect(config, owner) do
    scheme = if config.uri.scheme == "https", do: :https, else: :http

    with {:ok, conn} <-
           Mint.HTTP.connect(
             scheme,
             config.uri.host,
             config.uri.port,
             Config.connect_options(config)
           ),
         {:ok, conn} <- transfer(conn, owner) do
      {:ok, conn}
    else
      {:error, _reason} -> {:error, :connect_failed}
    end
  rescue
    ArgumentError -> {:error, :connect_failed}
    ErlangError -> {:error, :connect_failed}
  end

  defp transfer(conn, owner) do
    case Mint.HTTP.controlling_process(conn, owner) do
      {:ok, conn} ->
        {:ok, conn}

      {:error, reason} ->
        Mint.HTTP.close(conn)
        {:error, reason}
    end
  end
end
