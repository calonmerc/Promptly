defmodule Promptly.Audio.UploadTest do
  use Promptly.DataCase

  alias Promptly.Audio.Upload
  alias Promptly.Library.Clip

  setup do
    on_exit(fn -> File.rm_rf(Path.join(Promptly.Paths.data_dir(), "clips")) end)
  end

  test "returns the absolute path under the clips folder" do
    file = "abc.wav"
    File.write!(Promptly.Paths.join("clips", file), "x")

    assert {:ok, path} = Upload.path(%Clip{file: file})
    assert Path.type(path) == :absolute
    assert path == Path.expand(Path.join(Promptly.Paths.dir("clips"), file))
  end

  test "errors for a missing file or no file" do
    assert {:error, :enoent} = Upload.path(%Clip{file: "nope.wav"})
    assert {:error, :no_file} = Upload.path(%Clip{file: nil})
  end

  test "ignores directory parts in the stored name" do
    assert {:error, :enoent} = Upload.path(%Clip{file: "../../etc/passwd"})
  end
end
