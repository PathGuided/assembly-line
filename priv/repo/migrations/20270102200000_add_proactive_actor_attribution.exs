defmodule FactoryHarnessUi.Repo.Migrations.AddProactiveActorAttribution do
  use Ecto.Migration

  def change do
    alter table(:proactive_drafts) do
      add :resolved_by_name, :string
      add :resolved_by_user_id, :string
    end
  end
end
