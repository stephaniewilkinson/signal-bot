# Tests tagged :external call live APIs; run them with `mix test --include external`.
ExUnit.start(exclude: [:external])
Ecto.Adapters.SQL.Sandbox.mode(YonderbookClubs.Repo, :manual)
