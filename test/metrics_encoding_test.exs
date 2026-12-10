defmodule DataDiode.MetricsEncodingTest do
  @moduledoc """
  The operational metrics are served as JSON by `GET /api/metrics`, so every
  value `Metrics.get_stats/0` returns has to be encodable. `top_source_ips` was
  built with `Enum.take/2` over a map, which yields `{ip, count}` tuples: Jason
  rejects tuples, so the endpoint answered 500 as soon as a single packet had
  been seen - i.e. it broke exactly when there was traffic to report on.
  """
  use ExUnit.Case, async: false

  alias DataDiode.Metrics

  setup do
    if Process.whereis(Metrics) do
      Metrics.reset_stats()
    end

    :ok
  end

  test "top_source_ips is a list of JSON-encodable maps once traffic is recorded" do
    assert :ok = Metrics.track_source_ip("10.0.0.90")
    assert :ok = Metrics.track_source_ip("10.0.0.90")

    stats = Metrics.get_stats()

    assert [entry | _] = stats.top_source_ips
    assert %{ip: "10.0.0.90", packets: 2} = entry

    # The whole payload must survive a JSON round-trip, not just the list shape.
    assert {:ok, json} = Jason.encode(stats)
    assert json =~ ~s("10.0.0.90")
  end

  test "top_source_ips is an empty list when nothing has been received" do
    assert %{top_source_ips: []} = Metrics.get_stats()
    assert {:ok, _json} = Jason.encode(Metrics.get_stats())
  end
end
