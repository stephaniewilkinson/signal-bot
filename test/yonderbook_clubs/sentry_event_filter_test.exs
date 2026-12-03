defmodule YonderbookClubs.SentryEventFilterTest do
  use ExUnit.Case, async: true

  alias Sentry.Interfaces
  alias YonderbookClubs.SentryEventFilter

  defp log_event(text) do
    Sentry.Event.create_event(message: text)
  end

  defp exception_event(type, value, modules) do
    frames = Enum.map(modules, &%Interfaces.Stacktrace.Frame{module: &1, function: "f/1"})

    %{
      Sentry.Event.create_event([])
      | exception: [
          %Interfaces.Exception{
            type: type,
            value: value,
            stacktrace: %Interfaces.Stacktrace{frames: frames}
          }
        ]
    }
  end

  describe "database connection loss" do
    test "groups pool disconnect, handshake, and ssl errors into one issue" do
      messages = [
        ~s|Postgrex.Protocol (#PID<0.1564.0> ("db_conn_8")) disconnected: ** (DBConnection.ConnectionError) client #PID<0.1578.0> (:proc_lib) timed out because it queued and checked out the connection for longer than 15000ms|,
        ~s|Postgrex.Protocol (#PID<0.1560.0> ("db_conn_4")) disconnected: ** (DBConnection.ConnectionError) ssl recv (idle): timeout|,
        "Postgrex.Protocol (#PID<0.1560.0>) timed out because it was handshaking for longer than 15000ms"
      ]

      for text <- messages do
        assert SentryEventFilter.before_send(log_event(text)).fingerprint == [
                 "database-connection-lost"
               ]
      end
    end

    test "groups DBConnection.ConnectionError exceptions" do
      event = exception_event("DBConnection.ConnectionError", "ssl send: closed", [])
      assert SentryEventFilter.before_send(event).fingerprint == ["database-connection-lost"]
    end

    test "groups Oban's rollback MatchError" do
      event =
        exception_event(
          "MatchError",
          "no match of right hand side value:\n\n    {:error, :rollback}\n",
          [Oban.Queue.Producer, Oban.Engine]
        )

      assert SentryEventFilter.before_send(event).fingerprint == ["database-connection-lost"]
    end
  end

  describe "other errors" do
    test "leave the default grouping alone" do
      app_log = log_event("Reading save failed")
      assert SentryEventFilter.before_send(app_log).fingerprint == app_log.fingerprint

      app_match_error =
        exception_event("MatchError", "{:error, :rollback}", [YonderbookClubs.Readings])

      assert SentryEventFilter.before_send(app_match_error).fingerprint ==
               app_match_error.fingerprint
    end
  end
end
