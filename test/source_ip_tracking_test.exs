defmodule DataDiode.SourceIpTrackingTest do
  @moduledoc """
  `GET /api/metrics` advertises `top_source_ips`, and `Metrics.track_source_ip/1`
  implements it — but nothing in `lib/` ever called it, so the field was always
  empty on a running diode. A monitoring field that silently reports nothing is
  worse than an absent one: an operator watching for the source of a flood sees
  an empty list and concludes there is no traffic.
  """
  use ExUnit.Case, async: false

  alias DataDiode.Metrics
  alias DataDiode.S2.Decapsulator

  setup do
    Application.ensure_all_started(:data_diode)

    if Process.whereis(Metrics) do
      Metrics.reset_stats()
    end

    :ok
  end

  defp frame(src_ip, port, payload) do
    header = src_ip <> <<port::16>> <> payload
    header <> <<:erlang.crc32(header)::32>>
  end

  test "a decapsulated packet is attributed to its source in top_source_ips" do
    packet = frame(<<10, 0, 0, 90>>, 1234, "Important Command")

    # The return value depends on secure-storage availability (a full suite runs
    # with a storage path other tests have moved); attribution is what is under
    # test here, and it must happen as soon as the header verifies.
    Decapsulator.process_packet(packet)
    Decapsulator.process_packet(packet)

    stats = Metrics.get_stats()
    assert Enum.any?(stats.top_source_ips, &(&1.ip == "10.0.0.90" and &1.packets == 2))
    assert {:ok, _} = Jason.encode(stats)
  end

  test "a packet rejected by the checksum is not attributed to anyone" do
    header = <<10, 0, 0, 91>> <> <<1234::16>> <> "Important Command"
    corrupt = header <> <<0xDEADBEEF::32>>

    assert {:error, :integrity_check_failed} = Decapsulator.process_packet(corrupt)
    assert Metrics.get_stats().top_source_ips == []
  end
end
