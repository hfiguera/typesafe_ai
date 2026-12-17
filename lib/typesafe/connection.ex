defmodule TypeSafe.Connection do
  @moduledoc false
  alias TypeSafe.Config

  # A hot load can replace Mint and HPAX while a socket is still open. Compare
  # layouts with the loaded modules, not application metadata (which may still
  # report the old version). Never try to rebuild a peer's compression table.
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
