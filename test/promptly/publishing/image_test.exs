defmodule Promptly.Publishing.ImageTest do
  use ExUnit.Case, async: true

  alias Promptly.Publishing.Image

  setup do
    dir = Path.join(System.tmp_dir!(), "imgtest-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  test "reads PNG dimensions", %{dir: dir} do
    path = Path.join(dir, "a.png")

    File.write!(
      path,
      <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, 13::32, "IHDR", 1400::32, 1400::32, 8, 2, 0, 0, 0>>
    )

    assert {:ok, %{format: :png, width: 1400, height: 1400}} = Image.info(path)
  end

  test "reads JPEG dimensions after skipping other segments", %{dir: dir} do
    path = Path.join(dir, "a.jpg")

    File.write!(
      path,
      <<0xFF, 0xD8, 0xFF, 0xE0, 4::16, 0, 0, 0xFF, 0xDB, 4::16, 0, 0, 0xFF, 0xC0, 17::16, 8,
        3000::16, 2999::16, 3>>
    )

    assert {:ok, %{format: :jpeg, width: 2999, height: 3000}} = Image.info(path)
  end

  test "rejects other data", %{dir: dir} do
    path = Path.join(dir, "a.txt")
    File.write!(path, "hello world")
    assert {:error, :unsupported} = Image.info(path)
    assert {:error, :unreadable} = Image.info(Path.join(dir, "missing"))
  end
end
