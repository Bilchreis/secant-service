defmodule SecantService.Schemata do
  @moduledoc """
  Where the SECoP systems of a node are defined. The node's `schemata` property lists
  schema repository files (`kind: Repository`), each with the systems it holds and the
  files that define them. `resolve/1` fetches those and links every system reference
  `Name:version` to its definition: the line of the file on GitHub or GitLab, else the
  file, else the repository.

  Schema repositories rate-limit quickly. So `resolve/1` is for the background job only (the
  pages show what it stored), and concurrent fetches of one URL are one. A repository that
  loaded is cached for an hour, unless a later attempt may get more of it: no request is
  retried here, the job decides when to try again. Without this server every call fetches.

  The URLs come from the node, so the work one node can cause is bounded (the limits are
  below), files must be on the repository's own origin, and nothing raises on what is served.
  Private addresses are allowed: a lab network may have its own schema repositories.
  """
  use GenServer

  require Logger

  alias SecantService.Systems
  import SecantService.Util, only: [http_url?: 1]

  @table __MODULE__
  @ttl_ms :timer.hours(1)
  # schema files are a few kB; this keeps a document that downloads within
  # the parser's heap limit below
  @max_body_bytes 64_000
  @max_repositories 10
  @max_files 20
  @max_systems 500
  @max_redirects 3
  # per YAML document: real ones need well under a million words
  @max_parse_words 2_000_000
  @parse_timeout 5_000
  # one request
  @request_timeout 10_000
  # one repository: its file, then the others four at a time (@max_files / 4 rounds), each
  # within @request_timeout (redirects aside)
  @fetch_deadline 70_000
  @call_timeout @fetch_deadline + 5_000

  @typedoc "A system's definition: where it is and which repository holds it."
  @type definition :: %{url: String.t(), repository: String.t()}

  @typedoc """
  A repository of a node. `name` and `link` (its web page) are from the repository file.
  `ok?` is false when it could not be loaded, `complete?` when it or one of its files could
  not be, and `retry?` is true when a later attempt may get past that.
  """
  @type repository :: %{
          url: String.t(),
          name: String.t() | nil,
          link: String.t(),
          ok?: boolean(),
          complete?: boolean(),
          retry?: boolean(),
          systems: %{String.t() => definition()}
        }

  @type index :: %{repositories: [repository()], systems: %{String.t() => definition()}}

  @doc "An index without repositories."
  @spec empty() :: index()
  def empty, do: %{repositories: [], systems: %{}}

  @doc "The repository URLs of `node`'s `schemata` property, normalised and deduplicated."
  @spec urls(map() | nil) :: [String.t()]
  def urls(%{custom_properties: props}) when is_map(props) do
    case Map.get(props, "schemata") || Map.get(props, :schemata) do
      list when is_list(list) ->
        list
        |> Enum.filter(&http_url?/1)
        |> Enum.map(&normalize/1)
        |> Enum.uniq()
        |> Enum.take(@max_repositories)

      url when is_binary(url) ->
        if http_url?(url), do: [normalize(url)], else: []

      _ ->
        []
    end
  end

  def urls(_), do: []

  # so that one file is one URL, one request and one cache entry; `URI.to_string/1` also
  # leaves out a default port
  defp normalize(url) do
    uri = URI.parse(url)
    URI.to_string(%{uri | fragment: nil, host: String.downcase(uri.host)})
  end

  @doc """
  Fetches the repositories `urls`. A system that several of them define links to the first
  one listed.
  """
  @spec resolve([String.t()]) :: index()
  def resolve([]), do: empty()

  def resolve(urls) when is_list(urls) do
    repositories =
      urls
      |> Task.async_stream(&repository/1, timeout: :infinity, max_concurrency: 8)
      |> Enum.map(fn {:ok, repository} -> repository end)

    # reversed, so the first listed wins the merge
    systems =
      repositories
      |> Enum.reverse()
      |> Enum.reduce(%{}, fn repository, acc -> Map.merge(acc, repository.systems) end)

    %{repositories: repositories, systems: systems}
  end

  @doc "The definition of the system `system` in `version`, or nil."
  @spec definition(index(), String.t(), non_neg_integer()) :: definition() | nil
  def definition(%{systems: systems}, system, version),
    do: Map.get(systems, "#{system}:#{version}")

  def definition(_index, _system, _version), do: nil

  @doc """
  Whether a repository of `index`, or one of its files, failed in a way a
  later attempt may get past.
  """
  @spec retry?(index()) :: boolean()
  def retry?(%{repositories: repositories}), do: Enum.any?(repositories, & &1.retry?)

  @doc """
  An index of the repositories `urls`, none of them loaded. For one that can't be stored,
  so that its job still ends.
  """
  @spec unavailable([String.t()]) :: index()
  def unavailable(urls), do: %{repositories: Enum.map(urls, &failed(&1, false)), systems: %{}}

  @doc "`index` with only the systems `references` (`Name:version`)."
  @spec only(index(), [String.t()]) :: index()
  def only(index, references), do: %{index | systems: Map.take(index.systems, references)}

  @doc "`index` as stored with a recorded session, for `load/1`. The repositories lose their `systems`."
  @spec dump(index()) :: map()
  def dump(%{repositories: repositories, systems: systems}) do
    %{
      "repositories" =>
        Enum.map(
          repositories,
          &%{
            "url" => &1.url,
            "name" => &1.name,
            "link" => &1.link,
            "ok" => &1.ok?,
            "complete" => &1.complete?
          }
        ),
      "systems" =>
        Map.new(systems, fn {ref, definition} ->
          {ref, %{"url" => definition.url, "repository" => definition.repository}}
        end)
    }
  end

  @doc "The index `dump/1` stored, nil if nothing is stored yet."
  @spec load(map() | nil) :: index() | nil
  def load(%{"repositories" => repositories, "systems" => systems})
      when is_list(repositories) and is_map(systems) do
    %{
      repositories:
        for %{"url" => url, "link" => link} = repository <- repositories do
          %{
            url: url,
            name: repository["name"],
            link: link,
            ok?: repository["ok"] != false,
            complete?: repository["complete"] != false,
            retry?: false,
            systems: %{}
          }
        end,
      systems:
        for {ref, %{"url" => url, "repository" => repository}} <- systems, into: %{} do
          {ref, %{url: url, repository: repository}}
        end
    }
  end

  def load(_stored), do: nil

  defp repository(url) do
    case :ets.lookup(@table, url) do
      [{^url, repository, expires}] ->
        if expires > now(), do: repository, else: fetch_cached(url)

      [] ->
        fetch_cached(url)
    end
  rescue
    # the cache server is not started, or restarting
    ArgumentError -> fetch_repository(url)
  end

  defp fetch_cached(url) do
    GenServer.call(__MODULE__, {:fetch, url}, @call_timeout)
  catch
    :exit, _ -> failed(url, true)
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :set, :protected, read_concurrency: true])
    {:ok, %{waiting: %{}, tasks: %{}}}
  end

  @impl true
  def handle_call({:fetch, url}, from, state) do
    now = now()

    case :ets.lookup(@table, url) do
      [{^url, repository, expires}] when expires > now ->
        {:reply, repository, state}

      _ ->
        case state.waiting do
          %{^url => callers} ->
            {:noreply, put_in(state.waiting[url], [from | callers])}

          _ ->
            task =
              Task.Supervisor.async_nolink(SecantService.TaskSupervisor, fn ->
                fetch_repository(url)
              end)

            Process.send_after(self(), {:deadline, task.ref, task.pid}, @fetch_deadline)

            {:noreply,
             %{
               state
               | waiting: Map.put(state.waiting, url, [from]),
                 tasks: Map.put(state.tasks, task.ref, url)
             }}
        end
    end
  end

  @impl true
  def handle_info({ref, repository}, state) when is_map_key(state.tasks, ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, finish(state, ref, repository)}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state)
      when is_map_key(state.tasks, ref) do
    url = state.tasks[ref]
    Logger.warning("Loading the schema repository #{url} failed: #{inspect(reason)}")
    {:noreply, finish(state, ref, failed(url, true))}
  end

  def handle_info({:deadline, ref, pid}, state) when is_map_key(state.tasks, ref) do
    Process.demonitor(ref, [:flush])
    Process.exit(pid, :kill)
    url = state.tasks[ref]
    Logger.warning("Loading the schema repository #{url} took too long")
    {:noreply, finish(state, ref, failed(url, true))}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  defp finish(state, ref, repository) do
    {url, tasks} = Map.pop(state.tasks, ref)
    {callers, waiting} = Map.pop(state.waiting, url, [])
    now = now()
    # expired entries go, or the URLs of a node that varies them pile up
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:"=<", :"$1", now}], [true]}])

    if repository.ok? and not repository.retry?,
      do: :ets.insert(@table, {url, repository, now + @ttl_ms})

    Enum.each(callers, &GenServer.reply(&1, repository))
    %{state | tasks: tasks, waiting: waiting}
  end

  defp now, do: System.monotonic_time(:millisecond)

  @doc false
  @spec fetch_repository(String.t()) :: repository()
  def fetch_repository(url) do
    # after a redirect, its files are relative to where it is now
    with {:ok, text, at} <- get(url, &http_url?/1),
         {docs, all_parsed?} = documents(text),
         [first | _] = repositories <-
           for(%{doc: %{"kind" => "Repository"} = doc} <- docs, do: doc) do
      # the repository file may define systems itself, and hold several repository
      # documents: name and link are those of the first
      in_repository = systems_in(docs, at)
      name = if is_binary(first["name"]), do: first["name"]
      link = if http_url?(first["link"]), do: first["link"], else: at
      listed = repositories |> Enum.flat_map(&references(&1["systems"])) |> Enum.uniq()

      # a file that did not load leaves its systems linked to the repository
      {defined, complete?, retry?} =
        if listed == [] do
          {in_repository, all_parsed?, false}
        else
          # set by the first file that is rate limited: those after it are not requested
          limited = :atomics.new(1, [])

          repositories
          |> Enum.flat_map(&strings(&1["files"]))
          |> Enum.map(&file_url(at, &1))
          |> Enum.filter(&(&1 != nil and same_origin?(&1, at)))
          |> Enum.uniq()
          |> Enum.reject(&(&1 == file_url(at, "")))
          |> Enum.take(@max_files)
          |> Task.async_stream(&file_systems(&1, at, limited),
            timeout: :infinity,
            max_concurrency: 4
          )
          # in the listed order: the first file that defines a system wins
          |> Enum.reduce({in_repository, all_parsed?, false}, fn
            {:ok, {:ok, found}}, {acc, complete?, retry?} ->
              {Map.merge(found, acc), complete?, retry?}

            {:ok, :retry}, {acc, _complete?, _retry?} ->
              {acc, false, true}

            {:ok, :error}, {acc, _complete?, retry?} ->
              {acc, false, retry?}
          end)
        end

      systems =
        (listed ++ Map.keys(defined))
        |> Enum.uniq()
        |> Enum.take(@max_systems)
        |> Map.new(fn ref ->
          {ref, %{url: Map.get(defined, ref, link), repository: name || at}}
        end)

      %{
        url: url,
        name: name,
        link: link,
        ok?: true,
        complete?: complete?,
        retry?: retry?,
        systems: systems
      }
    else
      {:retry, _status} -> failed(url, true)
      _ -> failed(url, false)
    end
  end

  defp failed(url, retry?) do
    %{url: url, name: nil, link: url, ok?: false, complete?: false, retry?: retry?, systems: %{}}
  end

  # `{:ok, %{"Name:version" => link}}` of the systems defined in the file, `:retry` after
  # a failure that may pass, else `:error`. Redirects stay within the repository's origin.
  defp file_systems(url, repository, limited) do
    with :ok <- if(:atomics.get(limited, 1) == 1, do: {:retry, 429}, else: :ok),
         {:ok, text, at} <-
           get(url, &(same_origin?(&1, repository) and :atomics.get(limited, 1) == 0)),
         {docs, true} <- documents(text) do
      {:ok, systems_in(docs, at)}
    else
      {:retry, 429} ->
        :atomics.put(limited, 1, 1)
        :retry

      {:retry, _status} ->
        :retry

      _ ->
        :error
    end
  end

  defp systems_in(docs, url) do
    for %{doc: %{"kind" => "System"} = doc, line: line} <- docs,
        {:ok, name, version} <- [reference(doc)],
        into: %{},
        do: {"#{name}:#{version}", browse_url(url, line)}
  end

  # Without a `version` the name may carry it. A version of another type is no reference.
  defp reference(%{"name" => name, "version" => version})
       when is_binary(name) and is_integer(version) and version >= 0,
       do: {:ok, name, version}

  defp reference(%{"name" => name} = doc) when is_binary(name) and not is_map_key(doc, "version"),
    do: Systems.parse_reference(name)

  defp reference(_), do: :error

  defp references(list) when is_list(list) do
    for ref <- list, {:ok, name, version} <- [Systems.parse_reference(ref)] do
      "#{name}:#{version}"
    end
  end

  defp references(_), do: []

  defp strings(list) when is_list(list), do: Enum.filter(list, &is_binary/1)
  defp strings(_), do: []

  # Only the fields used here, with the lists capped: what a parse returns stays small,
  # however large the document grew.
  defp slim(doc) do
    %{}
    |> put_string(doc, "kind")
    |> put_string(doc, "name")
    |> put_string(doc, "link")
    |> then(fn slim ->
      case doc do
        %{"version" => v} when is_integer(v) -> Map.put(slim, "version", v)
        %{"version" => _} -> Map.put(slim, "version", :invalid)
        _ -> slim
      end
    end)
    # deduplicated before the cap, so that repeats can't crowd out other files
    |> Map.put(
      "files",
      doc["files"]
      |> strings()
      |> Enum.filter(&storable?/1)
      |> Enum.uniq()
      |> Enum.take(200)
    )
    |> Map.put("systems", doc["systems"] |> definitions() |> Enum.take(@max_systems))
  end

  defp put_string(slim, doc, key) do
    if storable?(doc[key]), do: Map.put(slim, key, doc[key]), else: slim
  end

  # this is stored with a node, and Postgres takes no NUL in JSON
  defp storable?(value) when is_binary(value) and byte_size(value) <= 2_000,
    do: String.valid?(value) and not String.contains?(value, <<0>>)

  defp storable?(_value), do: false

  defp definitions(list) when is_list(list) do
    for entry <- list,
        ref = (is_map(entry) && entry["definition"]) || entry,
        storable?(ref),
        do: ref
  end

  defp definitions(_), do: []

  # `{[%{doc: map, line: line}], all_parsed?}`, `line` being that of the document's `name:`
  # key, or its first. Parsed one by one, so that a bad document spoils only itself.
  defp documents(text) do
    text
    |> String.split(~r/\r?\n/)
    |> Enum.with_index(1)
    |> Enum.flat_map(&split_document_start/1)
    |> Enum.chunk_by(fn {line, _} -> separator?(line) end)
    |> Enum.reject(fn [{line, _} | _] -> separator?(line) end)
    |> Enum.reduce({[], true}, fn [{_, first} | _] = lines, {docs, all_parsed?} ->
      source = Enum.map_join(lines, "\n", &elem(&1, 0))

      case parse_yaml(source) do
        {:ok, doc} when is_map(doc) ->
          line =
            Enum.find_value(lines, first, fn {text, n} ->
              if Regex.match?(~r/\Aname\s*:/, text), do: n
            end)

          {[%{doc: doc, line: line} | docs], all_parsed?}

        # no mapping, or blank
        {:ok, _other} ->
          {docs, all_parsed?}

        _ ->
          {docs, false}
      end
    end)
    |> then(fn {docs, all_parsed?} -> {Enum.reverse(docs), all_parsed?} end)
  end

  defp separator?(line), do: Regex.match?(~r/\A(---|\.\.\.)(\s|\z)/, line)

  # `--- {kind: System, ...}`: the separator, then content on the same line
  defp split_document_start({line, n}) do
    case Regex.run(~r/\A---\s+([^#\s].*)\z/, line) do
      [_, content] -> [{"---", n}, {content, n}]
      nil -> [{line, n}]
    end
  end

  # yamerl expands aliases without sharing, so a small document can grow without bound: in
  # a process of its own it can be killed.
  defp parse_yaml(source) do
    {pid, ref} =
      spawn_monitor(fn ->
        Process.flag(:max_heap_size, %{size: @max_parse_words, kill: true, error_logger: false})
        # so that it ends even when its caller was killed
        {:ok, _} = :timer.kill_after(@parse_timeout)

        result =
          try do
            case YamlElixir.read_from_string(source) do
              {:ok, doc} when is_map(doc) -> {:ok, slim(doc)}
              {:ok, _other} -> {:ok, nil}
              error -> error
            end
          rescue
            _ -> :error
          catch
            _, _ -> :error
          end

        exit({:parsed, result})
      end)

    receive do
      {:DOWN, ^ref, :process, ^pid, {:parsed, {:ok, doc}}} when is_map(doc) -> {:ok, doc}
      {:DOWN, ^ref, :process, ^pid, {:parsed, {:ok, _other}}} -> {:ok, nil}
      {:DOWN, ^ref, :process, ^pid, {:parsed, _error}} -> :error
      {:DOWN, ^ref, :process, ^pid, _killed} -> :error
    after
      @parse_timeout ->
        Process.exit(pid, :kill)

        receive do
          {:DOWN, ^ref, :process, ^pid, _} -> :error
        end
    end
  end

  # `{:ok, body, url}` with the URL it was served from, after redirects that `allowed?`
  # accepts
  defp get(url, allowed?, hops \\ @max_redirects) do
    options =
      Keyword.merge(
        [
          receive_timeout: @request_timeout,
          request_timeout: @request_timeout,
          connect_options: [timeout: 5_000],
          # not retried here: the repositories rate-limit quickly, and the
          # job that resolves a node tries again later
          retry: false,
          # followed below, where each target is checked
          redirect: false,
          decode_body: false,
          # streaming also asks for no compression, which would get around the limit
          into: &collect_limited/2
        ],
        Application.get_env(:secant_service, :schemata_req_options, [])
      )

    case Req.get(url, options) do
      {:ok, %Req.Response{status: 200, body: body} = response}
      when is_binary(body) and not is_map_key(response.private, :too_large) ->
        {:ok, body, url}

      {:ok, %Req.Response{status: status}} when status in [408, 429] or status >= 500 ->
        {:retry, status}

      {:ok, %Req.Response{status: status} = response}
      when status in [301, 302, 303, 307, 308] and hops > 0 ->
        with [location | _] <- Req.Response.get_header(response, "location"),
             target when is_binary(target) <- file_url(url, location),
             true <- http_url?(target) and storable?(target) and allowed?.(target) do
          get(target, allowed?, hops - 1)
        else
          _ -> :error
        end

      {:ok, %Req.Response{}} ->
        :error

      # A timeout, a refused or closed connection, a TLS failure, a failed name lookup:
      # Erlang reports a resolver that is down as :nxdomain too.
      {:error, _exception} ->
        {:retry, :transport}
    end
  rescue
    # e.g. no connection from the pool in time
    _ -> {:retry, :exception}
  end

  defp collect_limited({:data, data}, {request, response}) do
    body = response.body <> data

    if byte_size(body) > @max_body_bytes,
      do: {:halt, {request, Req.Response.put_private(%{response | body: ""}, :too_large, true)}},
      else: {:cont, {request, %{response | body: body}}}
  end

  defp file_url(base, file) do
    uri = base |> URI.parse() |> URI.merge(file)
    URI.to_string(%{uri | fragment: nil, host: uri.host && String.downcase(uri.host)})
  rescue
    _ -> nil
  end

  defp same_origin?(url, base) do
    origin = fn uri -> {uri.scheme, uri.host && String.downcase(uri.host), uri.port} end
    http_url?(url) and origin.(URI.parse(url)) == origin.(URI.parse(base))
  end

  @doc false
  # the web page of a raw file on GitHub or GitLab, at `line`; other hosts get the raw file
  def browse_url(url, line) do
    uri = URI.parse(url)

    cond do
      uri.host == "raw.githubusercontent.com" and is_binary(uri.path) ->
        case String.split(String.trim_leading(uri.path, "/"), "/") do
          [owner, repo, "refs", kind, ref | path] when kind in ["heads", "tags"] and path != [] ->
            github(owner, repo, ref, path, line)

          [owner, repo, ref | path] when path != [] ->
            github(owner, repo, ref, path, line)

          _ ->
            url
        end

      is_binary(uri.path) and String.contains?(uri.path, "/-/raw/") ->
        URI.to_string(%{
          uri
          | path: String.replace(uri.path, "/-/raw/", "/-/blob/", global: false),
            query: nil,
            fragment: "L#{line}"
        })

      true ->
        url
    end
  end

  defp github(owner, repo, ref, path, line) do
    "https://github.com/#{owner}/#{repo}/blob/#{ref}/#{Enum.join(path, "/")}#L#{line}"
  end
end
