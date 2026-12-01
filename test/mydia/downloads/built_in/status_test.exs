defmodule Mydia.Downloads.BuiltIn.StatusTest do
  use ExUnit.Case, async: true

  alias Mydia.Downloads.BuiltIn.Status

  setup do
    name = :"status_#{System.unique_integer([:positive])}"
    topic = "built_in_status:test:#{System.unique_integer([:positive])}"
    start_supervised!({Status, name: name, topic: topic})
    Phoenix.PubSub.subscribe(Mydia.PubSub, topic)
    %{name: name}
  end

  test "carries config warnings from start" do
    name = :"status_w_#{System.unique_integer([:positive])}"
    start_supervised!({Status, name: name, warnings: [{:invalid_port, "x"}]}, id: name)
    assert %Status{warnings: [{:invalid_port, "x"}]} = Status.get(name)
  end

  test "concurrent puts broadcast in the order they were applied", %{name: name} do
    tasks = for n <- 1..50, do: Task.async(fn -> Status.put(name, :port, {:static, n}) end)
    Task.await_many(tasks)

    # Other async tests broadcast on the same topic; only these ports count.
    last =
      Enum.reduce(1..50, nil, fn _, _ ->
        assert_receive {:built_in_status, %Status{port: {:static, n} = port}} when n in 1..50
        port
      end)

    # The last broadcast is the state the Agent ended in.
    assert Status.get(name).port == last
  end

  describe "blocking_reason/1" do
    test "nil when the engine is running" do
      assert Status.blocking_reason(%Status{engine: :running}) == nil
    end

    test "the engine reason otherwise" do
      assert Status.blocking_reason(%Status{engine: {:crashed, {:engine_exit, 1}, 5}}) ==
               {:engine_exit, 1}

      assert Status.blocking_reason(%Status{engine: :starting}) == :engine_starting
    end

    test "low disk space does not block a running engine" do
      status = %Status{engine: :running, disk: {:low, %{free: "1.0 GB", reserve: "5 GB"}}}
      assert Status.blocking_reason(status) == nil
    end
  end

  describe "low disk space" do
    test "starts ok and is described with free space and the reserve", %{name: name} do
      assert Status.get(name).disk == :ok
      :ok = Status.put(name, :disk, {:low, %{free: "1.0 GB", reserve: "5 GB"}})
      assert %Status{disk: {:low, _}} = Status.get(name)

      assert Status.describe({:low_disk, %{free: "1.0 GB", reserve: "5 GB"}}) ==
               "The download volume is low on space (1.0 GB free, 5 GB kept free). Downloads are paused until space frees up."
    end
  end

  describe "describe/1" do
  end
end
