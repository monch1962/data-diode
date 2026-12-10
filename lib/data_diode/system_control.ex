defmodule DataDiode.SystemControl do
  @moduledoc """
  Resolves and runs the host restart / power-off commands.

  The release image is a minimal alpine userland: `shutdown` is frequently
  absent while busybox still provides `reboot` and `poweroff`. Resolving at the
  boundary means a control request either runs a command that exists or reports
  that it cannot run one — never a `200` for a no-op, which an operator serving
  a failed data diode would read as "the node is powering down".

  Every command is dispatched through `run_command/2`, which returns an error
  tuple instead of raising, so a missing binary cannot take out the process that
  requested it.
  """

  require Logger

  @type action :: :restart | :power_off
  @type command :: {String.t(), [String.t()]}

  # Ordered by preference. A delayed `shutdown` is preferred so the HTTP
  # response (or log line) is emitted before the machine goes away; busybox
  # provides the immediate fallbacks where `shutdown` is not installed.
  @candidates %{
    restart: [{"shutdown", ["-r", "+1"]}, {"reboot", []}],
    power_off: [{"shutdown", ["-h", "+1"]}, {"poweroff", []}, {"halt", []}]
  }

  @doc """
  Returns the first candidate command for `action` that exists on this host.

  Unknown actions are rejected rather than mapped to a default: a typo in a
  caller must not power the node off.
  """
  @spec resolve(atom()) :: {:ok, command()} | {:error, :unknown_action | :unavailable}
  def resolve(action) when is_atom(action) do
    case Map.fetch(@candidates, action) do
      {:ok, candidates} -> first_available(candidates)
      :error -> {:error, :unknown_action}
    end
  end

  defp first_available([]), do: {:error, :unavailable}

  defp first_available([{cmd, args} | rest]) do
    if System.find_executable(cmd), do: {:ok, {cmd, args}}, else: first_available(rest)
  end

  @doc "True when this host has a command for `action`."
  @spec available?(atom()) :: boolean()
  def available?(action), do: match?({:ok, _}, resolve(action))

  @doc "Runs the first available command for `action`."
  @spec run(atom()) :: {:ok, String.t()} | {:error, term()}
  def run(action) do
    case resolve(action) do
      {:ok, {cmd, args}} ->
        Logger.warning("SystemControl: running #{cmd} #{Enum.join(args, " ")}")
        run_command(cmd, args)

      {:error, reason} ->
        Logger.error("SystemControl: no command available for #{inspect(action)} (#{reason})")
        {:error, reason}
    end
  end

  @doc """
  Runs an external command, returning an error instead of raising.

  Also used for the read-only health probes: the release image ships a minimal
  userland, so `uptime`/`df` may be absent and a monitoring endpoint must report
  the probe as unknown rather than fail.
  """
  @spec run_command(String.t(), [String.t()]) :: {:ok, String.t()} | {:error, term()}
  def run_command(cmd, args) do
    case System.cmd(cmd, args, stderr_to_stdout: true) do
      {output, 0} -> {:ok, output}
      {output, code} -> {:error, {:exit_status, code, output}}
    end
  rescue
    e in ErlangError -> {:error, e.original}
    other -> {:error, other}
  end
end
