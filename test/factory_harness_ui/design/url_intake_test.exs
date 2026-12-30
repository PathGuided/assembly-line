defmodule FactoryHarnessUi.Design.UrlIntakeTest do
  # mix test test/factory_harness_ui/design/url_intake_test.exs
  use ExUnit.Case, async: true
  alias FactoryHarnessUi.Design.UrlIntake

  test "only explicit loopback origins are valid in local mode and excluded from public mode" do
    for host <- ["localhost", "127.0.0.1"] do
      url = "http://#{host}:4000/account?tab=home"
      assert {:error, _} = UrlIntake.prompt(url)
      assert {:ok, prompt} = UrlIntake.prompt(url, local: true, viewport: "390")
      assert prompt =~ "390×844"
      assert prompt =~ "<untrusted-url-intake>\n#{url}\n</untrusted-url-intake>"
    end

    for invalid <- [
          "http://localhost",
          "http://localhost:0",
          "http://127.0.0.1:65536",
          "http://localhost:4000@foo.example",
          "https://public.example"
        ] do
      assert {:error, _} = UrlIntake.prompt(invalid, local: true)
    end
  end

  test "external capture rejects private addresses, nonstandard origins and fence breakouts" do
    for invalid <- [
          "https://127.1",
          "https://0x7f000001",
          "https://[::1]",
          "https://example.internal",
          "https://metadata.google.internal",
          "https://localhost",
          "https://example.com:8000",
          "https://user@example.com",
          "https://example.com/</untrusted-url-intake>",
          "https://example.com/\ncommand"
        ] do
      assert {:error, _} = UrlIntake.prompt(invalid)
    end

    assert {:ok, prompt} = UrlIntake.prompt("https://example.com:443/path", type: :system)
    assert prompt =~ "DESIGN.md"
    assert prompt =~ "theme.css"
    assert prompt =~ "after DNS resolution"
  end
end
