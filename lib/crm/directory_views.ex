defmodule Crm.DirectoryViews do
  @moduledoc """
  A private collection per member and directory. The revision covers selection and
  definitions together. Writers share the engine's lock with subject erasure.
  """
  import Ecto.Query
  alias Crm.Repo
  alias EhosContract.{Personal, Store}

  @type collection :: %{revision: String.t() | nil, selected: String.t() | nil, views: map()}

  @spec read(String.t(), atom()) :: {:ok, collection()} | {:unreadable, String.t()} | :invalid
  def read(owner, kind) do
    row = Repo.one(query(owner, kind))

    result = decode(row, owner, kind)
    revision = if row, do: elem(row, 0)
    if current?(owner, kind, revision), do: result, else: :invalid
  rescue
    ArgumentError -> :invalid
  end

  defp decode(nil, _, _), do: {:ok, %{revision: nil, selected: nil, views: %{}}}

  defp decode({revision, sealed}, owner, kind) do
    subject = {:workspace_member, owner}
    keys = Personal.for_reading(Repo, [subject])
    decode_collection(keys, subject, kind, revision, sealed)
  end

  defp decode_collection(keys, _, _, _, _) when map_size(keys) == 0, do: :invalid

  defp decode_collection(keys, subject, kind, revision, sealed) do
    open = Personal.opener(keys, "crm.directory_views")

    with {:ok, %{"version" => 1, "selected" => selected, "views" => views} = payload} <-
           open.("#{kind}.#{revision}", subject, sealed),
         true <- map_size(payload) == 3 and is_map(views),
         true <- is_nil(selected) or Map.has_key?(views, selected),
         true <- Enum.all?(views, &valid?/1) do
      {:ok, %{revision: revision, selected: selected, views: views}}
    else
      _ -> {:unreadable, revision}
    end
  end

  defp valid?({id, %{"name" => name, "definition" => definition} = v}) when map_size(v) == 2 do
    match?({:ok, ^id}, Ecto.UUID.cast(id)) and is_binary(name) and byte_size(name) in 1..160 and
      is_map(definition)
  end

  defp valid?(_), do: false

  @spec current?(String.t(), atom(), String.t() | nil) :: boolean()
  def current?(owner, kind, revision) do
    latest = Repo.one(from v in exclude(query(owner, kind), :select), select: v.revision)

    revision == latest and active?(owner)
  end

  @spec active?(String.t()) :: boolean()
  def active?(owner),
    do: MapSet.size(Personal.erased_among(Repo, [{:workspace_member, owner}])) == 0

  @spec write(String.t(), atom(), collection()) :: :ok | :invalid
  def write(owner, kind, data) do
    subject = {:workspace_member, owner}
    prepared = Personal.prepare(Repo, [subject])

    result =
      Repo.transaction(fn ->
        Store.lock(Repo)

        with true <- current?(owner, kind, data.revision),
             {:ok, keys} <- Personal.for_writing(Repo, prepared) do
          revision = Ecto.UUID.generate()
          payload = %{version: 1, selected: data.selected, views: data.views}

          sealed =
            Personal.sealer(keys, "crm.directory_views").("#{kind}.#{revision}", subject, payload)

          row = %{
            member_id: owner,
            directory: to_string(kind),
            revision: revision,
            sealed: sealed
          }

          Repo.insert_all("directory_views", [row],
            on_conflict: {:replace, [:revision, :sealed]},
            conflict_target: [:member_id, :directory]
          )

          :ok
        else
          _ -> Repo.rollback(:invalid)
        end
      end)

    if result == {:ok, :ok}, do: :ok, else: :invalid
  end

  defp query(owner, kind) do
    from v in "directory_views",
      where: v.member_id == ^owner and v.directory == ^to_string(kind),
      select: {v.revision, v.sealed}
  end
end
