defmodule SecantService.SecopCheck do
  @moduledoc """
  Checks a node's description against the SECoP specification with
  secop-checker (https://github.com/SampleEnvironment/secop-checker).

  The checker downloads every repository the description lists in its
  `schemata` property, so a check can take seconds and can fail on the
  network. It runs in the background, see the `:run_secop_check` trigger of
  `SecantService.SecNodes.SecNode`.
  """
  require Logger

  alias SecantService.Python

  @typedoc "What is stored as `check_result`: the rules' version and the diagnostics."
  @type result :: %{String.t() => term()}

  @doc """
  Checks `describe_str` against the rules for `secop_version`, the version
  the node reported (e.g. "v1.0").

  Returns `{:transient, result}` when a remote `schemata` repository could not
  be loaded, which a later attempt may get past.
  """
  @spec run(String.t(), String.t() | nil) :: {:ok, result} | {:transient, result}
  def run(describe_str, secop_version) do
    version = check_version(secop_version)

    {status, diags} =
      try do
        {result, _globals} =
          Python.eval_quietly(
            """
            from secop_check import Catastrophe, Context, Diagnostic, Severity
            from secop_check.checker import Checker

            descr_str = descr.decode('utf-8') if isinstance(descr, bytes) else str(descr)
            version_str = version.decode('utf-8') if isinstance(version, bytes) else str(version)

            try:
                checker = Checker(version_str, [], 'json')
            except Catastrophe:
                # the version has no rule set in this checker release
                checker = None
                diags = [Diagnostic(Severity.CATASTROPHIC, '', Context(path=[]),
                                    f'no check rules for SECoP version {version_str}')]

            if checker is not None:
                try:
                    checker.check(descr_str)
                except Catastrophe:
                    # the diagnostic that stopped the check is already recorded
                    pass
                except Exception as err:
                    # a bug in the checker: keep what it found up to there
                    checker.get_diags().append(
                        Diagnostic(Severity.CATASTROPHIC, '', Context(path=[]),
                                   f'the checker failed: {type(err).__name__}: {err}'))
                diags = checker.get_diags()

            # a remote repository that did not load (timeout, connection
            # error, server error) may load on the next attempt
            transient = any(
                d.severity == Severity.CATASTROPHIC
                and d.msg.startswith('could not load repository YAML from ')
                and '://' in d.msg
                for d in diags)

            diag_list = []

            for diag in diags:
                step = f' [{diag.step}]' if diag.step else ''
                ctx = ' / '.join(str(item) for item in diag.ctx.path).strip()
                if ctx:
                    ctx += ': '

                diag_list.append({"severity": diag.severity.name,
                "step": diag.step,
                "message": diag.msg,
                "ctx": [[type(item).__name__, item.name] for item in diag.ctx.path],
                "text":f'{diag.severity.name}{step}: {ctx}{diag.msg}'
                })

            (transient, diag_list)
            """,
            %{"descr" => describe_str, "version" => version}
          )

        case Pythonx.decode(result) do
          {true, diags} -> {:transient, diags}
          {false, diags} -> {:ok, diags}
        end
      rescue
        e in Pythonx.Error ->
          Logger.error("Python runtime error in SECoP check: #{inspect(e)}")

          {:ok,
           [
             %{
               "severity" => "FATAL",
               "step" => "undefined",
               "message" => "SECoP Check Crashed",
               "ctx" => [],
               "text" => "SECoP Check Crashed"
             }
           ]}
      end

    {status, %{"version" => version, "result" => diags}}
  end

  @doc """
  The checker names its rule sets by bare version ("1.0", "2.0"). A node
  that reports no usable version is checked against 1.0.
  """
  def check_version(secop_version) when is_binary(secop_version) do
    case Regex.run(~r/^[vV]?(\d+\.\d+)$/, String.trim(secop_version)) do
      [_, version] -> version
      nil -> "1.0"
    end
  end

  def check_version(_secop_version), do: "1.0"
end
