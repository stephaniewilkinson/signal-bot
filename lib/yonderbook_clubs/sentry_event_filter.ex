defmodule YonderbookClubs.SentryEventFilter do
  @moduledoc """
  Sentry `before_send` callback that enriches events with app-specific context.

  Promotes Logger metadata keys into Sentry tags so they appear as filterable
  fields in the Sentry dashboard. Also attaches the OTP app version.

  Groups database connection loss into a single issue. When Postgres becomes
  unreachable, every pooled connection and Oban's job fetcher report their own
  error with a different message, which otherwise splits one outage into many
  Sentry issues.
  """

  @logger_metadata_keys [:club_id, :sender_uuid, :command, :group_id]

  @spec before_send(Sentry.Event.t()) :: Sentry.Event.t()
  def before_send(event) do
    event
    |> add_app_version()
    |> promote_logger_metadata()
    |> group_db_connection_errors()
  end

  @db_connection_fingerprint ["database-connection-lost"]

  defp group_db_connection_errors(event) do
    if db_connection_error?(event) do
      %{event | fingerprint: @db_connection_fingerprint}
    else
      event
    end
  end

  defp db_connection_error?(event) do
    db_connection_message?(event.message) or
      Enum.any?(event.exception || [], &db_connection_exception?/1)
  end

  defp db_connection_message?(%{formatted: text}) when is_binary(text) do
    String.contains?(text, "DBConnection.ConnectionError") or
      (String.contains?(text, "Postgrex.Protocol") and String.contains?(text, "timed out"))
  end

  defp db_connection_message?(_), do: false

  defp db_connection_exception?(%{type: "DBConnection.ConnectionError"}), do: true

  # Oban's producer asserts that fetching jobs succeeds, so a dropped connection
  # mid-fetch surfaces as `MatchError: {:error, :rollback}`. The producer restarts
  # and the rolled-back jobs remain available, so it belongs with the outage.
  defp db_connection_exception?(%{type: "MatchError", value: value} = exception)
       when is_binary(value) do
    String.contains?(value, "{:error, :rollback}") and oban_frame?(exception)
  end

  defp db_connection_exception?(_), do: false

  defp oban_frame?(%{stacktrace: %{frames: frames}}) when is_list(frames) do
    Enum.any?(frames, fn
      %{module: module} when is_atom(module) and not is_nil(module) ->
        String.starts_with?(inspect(module), "Oban.")

      _frame ->
        false
    end)
  end

  defp oban_frame?(_), do: false

  defp add_app_version(event) do
    version =
      case :application.get_key(:yonderbook_clubs, :vsn) do
        {:ok, vsn} -> List.to_string(vsn)
        :undefined -> "unknown"
      end

    update_in(event.tags, &Map.put(&1, :app_version, version))
  end

  defp promote_logger_metadata(event) do
    metadata = Logger.metadata()

    tags =
      @logger_metadata_keys
      |> Enum.reduce(%{}, fn key, acc ->
        case Keyword.fetch(metadata, key) do
          {:ok, value} -> Map.put(acc, key, to_string(value))
          :error -> acc
        end
      end)

    if map_size(tags) > 0 do
      update_in(event.tags, &Map.merge(&1, tags))
    else
      event
    end
  end
end
