defmodule DataDiode.SystemControlTest do
  alias DataDiode.SystemControl
  use ExUnit.Case, async: true

  # ── R11a: a control action must resolve to a binary that exists ─────────
  # The alpine release stage has no `shutdown`; busybox still provides
  # `reboot`/`poweroff`. Reporting 503 forever on a host that *can* power off
  # is the mirror of reporting 200 on a no-op: both mislead the operator.

  test "restart resolves to a binary present on this host" do
    assert {:ok, {cmd, args}} = SystemControl.resolve(:restart)
    assert System.find_executable(cmd), "resolved #{cmd}, which is not on PATH"
    assert Enum.all?(args, &is_binary/1)
  end

  test "power off resolves to a binary present on this host" do
    assert {:ok, {cmd, _args}} = SystemControl.resolve(:power_off)
    assert System.find_executable(cmd), "resolved #{cmd}, which is not on PATH"
  end

  test "a delayed shutdown is preferred so the HTTP response can be sent first" do
    assert {:ok, {"shutdown", args}} = SystemControl.resolve(:restart)
    assert "+1" in args
  end

  test "an unknown action is rejected instead of defaulting to a power command" do
    assert {:error, :unknown_action} = SystemControl.resolve(:self_destruct)
    refute SystemControl.available?(:self_destruct)
    assert {:error, :unknown_action} = SystemControl.run(:self_destruct)
  end

  test "running a missing binary returns an error instead of raising" do
    assert {:error, :enoent} =
             SystemControl.run_command("definitely-not-a-real-binary-8f3a", [])
  end
end
