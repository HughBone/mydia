defmodule MydiaWeb.ImportTools do
  @moduledoc "Tool discovery and validation for the import MCP endpoint."
  alias Mydia.ImportRepair

  @id %{type: "string", format: "uuid"}
  @text %{type: "string", minLength: 1, maxLength: 1024}
  @provider %{type: "string", enum: ["tmdb", "tvdb"]}
  @page %{"after_id" => @id}
  @library %{"library_id" => @id, "folder" => @text}
  @candidate %{"candidate_id" => @id}
  @download %{"download_id" => @id}

  @mapping %{
    type: "object",
    properties: %{"path" => %{type: "string", minLength: 1, maxLength: 4096}, "episode_id" => @id},
    required: ["path"],
    additionalProperties: false
  }

  @tools [
    {"list_libraries", "List enabled import libraries and latest scan status.", %{}, []},
    {"scan_library",
     "Start a review scan. Omit folder for the whole library or pass a relative directory. Poll scan_status.",
     @library, ~w(library_id)},
    {"scan_status", "Read scan progress, counts and errors by run ID.", %{"run_id" => @id},
     ~w(run_id)},
    {"list_candidates",
     "List unresolved files, parsed episodes, matches and failure reasons. Optional relative folder. Pass next_after_id as after_id for more.",
     Map.merge(@library, @page), ~w(library_id)},
    {"search_matches",
     "Search metadata for a candidate by title. TV defaults to the library provider.",
     Map.merge(@candidate, %{"query" => @text, "provider" => @provider}), ~w(candidate_id query)},
    {"set_episode",
     "Save a single season and episode for one TV candidate, replacing any inferred episode list.",
     Map.merge(@candidate, %{
       "season" => %{type: "integer", minimum: 0, maximum: 9999},
       "episode" => %{type: "integer", minimum: 1, maximum: 99999}
     }), ~w(candidate_id season episode)},
    {"import_candidate",
     "Import one file now using its current match or both provider and provider_id from search_matches. Returns committed file IDs or a failure reason.",
     Map.merge(@candidate, %{
       "provider" => @provider,
       "provider_id" => %{type: "string", pattern: "^[1-9][0-9]{0,8}$"}
     }), ~w(candidate_id)},
    {"list_download_problems",
     "List failed or retrying download imports. Pass next_after_id as after_id for more.", @page,
     []},
    {"download_files",
     "Inspect a problem download's files, skip reasons, missing flags and allowed episode targets.",
     @download, ~w(download_id)},
    {"map_download_files",
     "Queue all wanted files in one call. Use paths and TV episode IDs from download_files. Omit episode_id for movies. Success closes the issue and may consume source files. Poll download_status.",
     Map.put(@download, "mappings", %{type: "array", minItems: 1, maxItems: 500, items: @mapping}),
     ~w(download_id mappings)},
    {"retry_download_import",
     "Retry a failed import using normal download client cleanup. Poll download_status until imported or failed.",
     @download, ~w(download_id)},
    {"download_status",
     "Check import outcome and failure reason. Include job_id from a retry or mapping to distinguish a previous failure from work still running.",
     Map.put(@download, "job_id", %{
       type: "integer",
       minimum: 1,
       maximum: 9_223_372_036_854_775_807
     }), ~w(download_id)}
  ]

  def list do
    for {name, description, properties, required} <- @tools do
      %{
        name: name,
        description: description,
        inputSchema: %{
          type: "object",
          properties: properties,
          required: required,
          additionalProperties: false
        }
      }
    end
  end

  def call(name, args, user) do
    case List.keyfind(@tools, name, 0) do
      nil ->
        :unknown

      {_, _, properties, required} ->
        if valid_args?(args, properties, required) do
          ImportRepair.call(name, args, user)
        else
          {:error, "Invalid arguments for #{name}. Check tools/list."}
        end
    end
  end

  defp valid_args?(args, properties, required) do
    is_map(args) and Enum.all?(required, &Map.has_key?(args, &1)) and
      Enum.all?(args, fn {key, value} -> valid?(properties[key], value) end)
  end

  defp valid?(%{items: item, minItems: low, maxItems: high}, values) when is_list(values),
    do: length(values) in low..high and Enum.all?(values, &valid?(item, &1))

  defp valid?(%{properties: props, required: required}, value),
    do: valid_args?(value, props, required)

  defp valid?(%{format: "uuid"}, value) when is_binary(value) and byte_size(value) == 36,
    do: match?({:ok, _}, Ecto.UUID.cast(value))

  defp valid?(%{enum: choices}, value), do: value in choices

  defp valid?(%{pattern: pattern}, value) when is_binary(value),
    do: Regex.match?(Regex.compile!(pattern), value)

  defp valid?(%{maxLength: max}, value) when is_binary(value),
    do:
      String.trim(value) != "" and String.length(value) <= max and
        not String.contains?(value, "\0")

  defp valid?(%{minimum: low, maximum: high}, value), do: is_integer(value) and value in low..high
  defp valid?(_, _), do: false
end
