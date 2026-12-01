defmodule Mydia.Downloads.BuiltIn.SupervisorTest do
  use ExUnit.Case, async: true

  alias Mydia.Downloads.BuiltIn.{Config, Engine, SpaceGuard, Status}
  alias Mydia.Downloads.BuiltIn.Supervisor, as: BuiltInSupervisor

  defp engine_spec(children) do
    Enum.find(children, &(Supervisor.child_spec(&1, []).id == Engine))
    |> Supervisor.child_spec([])
  end

  defp engine_opts(children) do
    {Engine, :start_link, [opts]} = engine_spec(children).start
    opts
  end

  test "disabled starts nothing" do
    assert BuiltInSupervisor.children(%Config{enabled?: false}, credentials: {"u", "p"}) == []
  end

  test "the space guard gets the config and the shared Status" do
    config = %Config{enabled?: true}
    children = BuiltInSupervisor.children(config, credentials: {"u", "p"})
    spec = Enum.find(children, &(Supervisor.child_spec(&1, []).id == SpaceGuard))
    {SpaceGuard, :start_link, [opts]} = Supervisor.child_spec(spec, []).start
    assert opts[:config] == config
    assert opts[:status] == Status
  end

  test "the engine's API port comes from the config" do
    children =
      BuiltInSupervisor.children(%Config{enabled?: true, api_port: 4036}, credentials: {"u", "p"})

    assert engine_opts(children)[:api_port] == 4036
  end

  test "the engine gets time to stop rqbit before it is killed" do
    children = BuiltInSupervisor.children(%Config{enabled?: true}, credentials: {"u", "p"})
    assert engine_spec(children).shutdown == 15_000
  end

  test "start_link builds its children from :config and registers no name" do
    pid =
      start_supervised!(
        {BuiltInSupervisor, config: %Config{enabled?: false}, credentials: {"u", "p"}}
      )

    assert Supervisor.which_children(pid) == []
    refute Process.whereis(BuiltInSupervisor) == pid
  end
end
