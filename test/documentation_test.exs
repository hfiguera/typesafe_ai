defmodule TypeSafe.DocumentationTest do
  use ExUnit.Case, async: true

  doctest_file("guides/testing.md")

  doctest TypeSafe
  doctest TypeSafe.Answer.Box
  doctest TypeSafe.Client
  doctest TypeSafe.Error
  doctest TypeSafe.Question
  doctest TypeSafe.Response
  doctest TypeSafe.Retry
end
