defmodule Mix.Tasks.Mydia.Gettext.Extract do
  @moduledoc """
  Extracts Gettext messages into `priv/gettext/*.pot`, like `mix gettext.extract`,
  but without recompiling the Gettext backend.

  ## Usage

      mix gettext.extract                       # aliased to this task in mix.exs
      mix gettext.extract --check-up-to-date    # fail if the POT files are stale
      mix gettext.extract --merge               # also merge into the .po files

  Upstream `gettext.extract` deletes every compile manifest and force-compiles the
  whole project, because messages are only collected while the gettext macros
  expand. Most of that time goes on `MydiaWeb.Gettext` itself, which turns every
  translated message of every locale into function clauses (well over a minute on
  its own) and contains no gettext calls at all.

  This task compiles the project normally (incremental, usually a no-op), then
  recompiles every other source file in memory with the extractor enabled. Nothing
  is written to `_build`, so the build stays warm, and the backend registers with
  the extractor by hand instead of being recompiled to do it. The output is the
  same POT files the upstream task writes.
  """
  use Mix.Task

  @shortdoc "Extracts Gettext messages without recompiling the Gettext backend"

  @switches [check_up_to_date: :boolean, merge: :boolean]

  @impl Mix.Task
  def run(args) do
    {opts, _rest} = OptionParser.parse!(args, switches: @switches)

    Mix.Task.run("compile")
    {:ok, _} = Application.ensure_all_started(:gettext)

    config = Mix.Project.config()
    pot_files = extract(config[:app], config)

    if opts[:check_up_to_date] do
      check_up_to_date!(pot_files)
    else
      write_pot_files(pot_files)
      if opts[:merge], do: merge(pot_files, args)
    end
  end

  defp extract(app, config) do
    modules = app_modules(app)
    backends = Enum.filter(modules, &backend?(&1, app))
    files = source_files(config[:elixirc_paths], backends ++ Enum.filter(modules, &rustler?/1))

    Gettext.Extractor.enable()
    Enum.each(backends, &Gettext.ExtractorAgent.add_backend/1)
    recompile_in_memory!(files)
    Gettext.Extractor.pot_files(app, config[:gettext] || [])
  after
    Gettext.Extractor.disable()
  end

  defp app_modules(app) do
    case Application.load(app) do
      :ok -> :ok
      {:error, {:already_loaded, ^app}} -> :ok
    end

    Enum.filter(Application.spec(app, :modules), &Code.ensure_loaded?/1)
  end

  defp backend?(module, app) do
    function_exported?(module, :__gettext__, 1) and module.__gettext__(:otp_app) == app
  end

  # Rustler modules rebuild their crate at compile time and cannot reload their
  # NIF in place, and they hold no gettext calls.
  defp rustler?(module), do: function_exported?(module, :rustler_init, 0)

  # The same files `mix compile` compiles, minus the sources of `skip`.
  defp source_files(elixirc_paths, skip) do
    skipped = MapSet.new(skip, &to_string(&1.module_info(:compile)[:source]))

    elixirc_paths
    |> Mix.Utils.extract_files([:ex])
    |> Enum.reject(&MapSet.member?(skipped, Path.expand(&1)))
  end

  @quiet_options [ignore_module_conflict: true, ignore_already_consolidated: true]

  defp recompile_in_memory!(files) do
    previous = Map.new(@quiet_options, fn {key, _} -> {key, Code.get_compiler_option(key)} end)
    Code.compiler_options(@quiet_options)

    try do
      # Diagnostics are the ones `mix compile` already reported, so they are
      # collected and dropped rather than printed a second time.
      {result, _diagnostics} =
        Code.with_diagnostics(fn ->
          Kernel.ParallelCompiler.compile(files, return_diagnostics: true)
        end)

      raise_on_errors!(result)
    after
      Code.compiler_options(previous)
    end
  end

  defp raise_on_errors!({:ok, _modules, _warnings}), do: :ok

  defp raise_on_errors!({:error, errors, _warnings}) do
    Mix.raise(
      "Recompiling for gettext extraction failed:\n" <>
        Enum.map_join(errors, "\n", &"  #{&1.file}:#{inspect(&1.position)}: #{&1.message}")
    )
  end

  defp check_up_to_date!(pot_files) do
    case for {path, {:changed, _contents}} <- pot_files, do: path do
      [] ->
        :ok

      stale ->
        Mix.raise("""
        mix gettext.extract failed due to --check-up-to-date.
        The following POT files were not extracted or are out of date:

        #{Enum.map_join(stale, "\n", &"  * #{Path.relative_to_cwd(&1)}")}
        """)
    end
  end

  defp write_pot_files(pot_files) do
    for {path, {:changed, contents}} <- pot_files do
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, contents)
      Mix.shell().info("Extracted #{Path.relative_to_cwd(path)}")
    end

    :ok
  end

  defp merge(pot_files, args) do
    pot_files
    |> Enum.map(fn {path, _} -> Path.dirname(path) end)
    |> Enum.uniq()
    |> Enum.each(&Mix.Tasks.Gettext.Merge.run([&1 | args]))
  end
end
