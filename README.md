# muse-coding-tmux

tmux の中でコーディングエージェント（Claude Code / Codex / Antigravity CLI）を対話モードのまま駆動するための、設定とスクリプトのセットです。Muse（個人 AI エージェント）が別のコーディングエージェントへ作業を委任する、という運用のために作りました。人間が直接使う場合にもそのまま使えます。

> A set of configuration and scripts for running coding agents (Claude Code / Codex / Antigravity CLI) interactively inside tmux. It was built for an orchestrating agent (Muse, a personal AI agent) that delegates coding work to another coding agent — and needs to *see* what the worker agent is doing. It works just as well when a human drives it directly.

## なぜ `-p`（非対話）ではなく tmux なのか / Why tmux, not `-p` (non-interactive)?

`claude -p "..."` のような非対話実行には、実運用で困る点があります。

Non-interactive execution such as `claude -p "..."` has several problems in real-world use:

- **承認待ちで黙って止まる**: git commit など一部の操作は承認が必要で、非対話だと誰も押せずに固まります。エラーにもならないので外から見分けがつきません
- **途中経過が見えない**: 出力は終了時にまとめて返るため、「作業中」と「停止中」の区別がつきません
- **引き継ぎが弱い**: 途中で落ちると、状態の復元は git の差分から推測するしかありません

- **It stalls silently waiting for approval**: Some operations, such as `git commit`, require approval. In non-interactive mode there is no one to approve them, so the process just hangs — without producing an error, making it indistinguishable from the outside.
- **No visibility into progress**: Output is returned all at once when the process finishes, so you cannot tell "working" from "stuck".
- **Weak handover**: If it dies midway, the only way to reconstruct its state is to guess from the git diff.

tmux で対話モードを回すと、画面（pane）をいつでも読め、承認ダイアログにはキー送信で答えられ、セッション自体が残ります。そこに hook の保険を組み合わせるのがこのリポジトリの形です。

Running the agent interactively in tmux lets you read its screen (pane) at any time, answer approval dialogs by sending keys, and keep the session itself alive. This repository combines that with hook-based guardrails as a safety net.

## 構成 / Components

| 部品 / Component | 役割 / Role |
|---|---|
| `bin/agent-tmux.sh` | tmux ドライバ。セッション起動・ブリーフ送信・画面キャプチャ・キー送信 / tmux driver: start sessions, send briefs, capture panes, send keys |
| `bin/agent-manifest.py` | セッション台帳（`sessions-manifest.json`）の記録・参照。起動したセッションの agent 種別・作業ディレクトリ・boot_id を自動記録する / Session ledger (`sessions-manifest.json`): records agent kind, workdir and boot_id for every launched session |
| `bin/vm-recover.sh` | VM 入れ替え・再起動からの自動復旧。boot_id の変化を検知し、台帳にあるセッションを立て直す（下記） / Automatic recovery from VM replacement / reboot: detects a boot_id change and relaunches ledger sessions (see below) |
| `claude/hooks/guard-bash.py` | Claude Code 用 PreToolUse hook。安全なコマンドは自動承認、危険な操作は拒否、それ以外は通常プロンプト / PreToolUse hook for Claude Code: auto-approves safe commands, denies dangerous operations, and falls through to the normal prompt for everything else |
| `claude/hooks/log-tool.py` | PostToolUse で全ツール実行を記録、Stop で完了イベントを記録 / Records every tool call via PostToolUse, and completion events on Stop |
| `claude/settings.example.json` | 上記 hook の配線例（`~/.claude/settings.json` 用） / Example wiring for the hooks above (for `~/.claude/settings.json`) |
| `codex/notify-agent.py` | Codex の `notify` 受け口。ターン完了イベントを記録 / Handler for Codex's `notify`; records turn-completion events |
| `codex/codex-update.sh` | Codex CLI と app-server デーモンをまとめて更新する / Updates the Codex CLI and its app-server daemon together (see the troubleshooting section below) |
| `codex/config.example.toml` | Codex 側の設定例 / Example configuration for Codex |
| `examples/brief.example.md` | 委任ブリーフ（作業指示書）の雛形 / Template for a delegation brief (work instructions) |
| `examples/vm-recover-local.example.sh` | ローカル拡張（マシン固有の復旧処理）のサンプル / Sample for the local extension (machine-specific recovery fixups) |

ログはすべて `~/agent-runs/`（環境変数 `AGENT_RUNS_DIR` で変更可）に集まります。

All logs are collected in `~/agent-runs/` (configurable via the `AGENT_RUNS_DIR` environment variable).

- `<session>.pane.log` — tmux pane の全出力 / Full tmux pane output
- `tool-calls.log` — Claude Code のツール実行履歴（JSONL） / Claude Code tool-call history (JSONL)
- `stop-events.log` / `last-stop.json` — Claude Code の完了イベント / Claude Code completion events
- `codex-events.log` — Codex のターン完了イベント / Codex turn-completion events

**完了検知は推測ではなくイベントで**行えるのが要点です。「プロセスが生きている」ことと「仕事が進んでいる」ことは別物なので、完了は Stop / notify の記録と、git のコミットの移動で確認します。

The key point is that **completion is detected from events, not guessed**. "The process is alive" and "the work is progressing" are different things, so completion is confirmed from Stop / notify records and from git commits moving forward.

## インストール / Installation

```bash
git clone https://github.com/kani-momonga/muse-coding-tmux.git
cd muse-coding-tmux
./install.sh
```

`install.sh` は次を行います（既存の設定ファイルは上書きしません）。

`install.sh` does the following (it never overwrites existing configuration files):

- `bin/agent-tmux.sh` を `~/bin/` へ / Copies `bin/agent-tmux.sh` to `~/bin/`
- hook スクリプトを `~/.claude/hooks/` へ、`notify-agent.py` を `~/.codex/` へ / Copies the hook scripts to `~/.claude/hooks/` and `notify-agent.py` to `~/.codex/`
- `~/.claude/settings.json` が無ければ example から作成（あればマージ手順を表示） / Creates `~/.claude/settings.json` from the example if it does not exist (otherwise, prints merge instructions)
- Codex 用に `~/.codex/config.toml` へ追加する `notify` 行を表示 / Prints the `notify` line to add to `~/.codex/config.toml` for Codex

前提: tmux、python3、Claude Code および/または Codex がインストール済みであること。

Prerequisites: tmux, python3, and Claude Code and/or Codex must already be installed.

## 使い方 / Usage

```bash
# 1. セッションを起動（対象リポジトリのディレクトリでエージェントが立ち上がる）
# 1. Start a session (the agent launches in the target repository's directory)
agent-tmux.sh start claude mytask ~/path/to/repo
agent-tmux.sh start codex  mytask ~/path/to/repo

# 2. 初回ダイアログの処理（画面を見て、キーで答える）
# 2. Handle the first-run dialogs (look at the screen, answer with keys)
agent-tmux.sh peek mytask          # 画面を確認 / Check the screen
agent-tmux.sh keys mytask Enter    # 例: ダイアログに Enter で答える / Example: answer a dialog with Enter

# 3. ブリーフ（作業指示ファイル）を送る
# 3. Send a brief (work instruction file)
agent-tmux.sh send mytask ./brief.md

# 4. 監視: 画面・ログ・完了イベント
# 4. Monitor: screen, logs, and completion events
agent-tmux.sh peek mytask 80
tail -f ~/agent-runs/tool-calls.log ~/agent-runs/stop-events.log

# 5. 終了
# 5. Stop
agent-tmux.sh kill mytask

# 作業だけ完了した場合（セッションは残す。VM 入れ替え時の復旧・報告の対象から外れる）
# When only the work is done (session stays up; excluded from VM-replacement recovery/reports)
agent-tmux.sh done mytask        # 解除は undone / Undo with: agent-tmux.sh undone mytask
```

起動時の承認モード:

Approval modes at launch:

- **Claude**: `--permission-mode auto`（承認プロンプトは auto mode が処理し、危険なコマンドは hook が拒否） / Approval prompts are handled by auto mode; dangerous commands are still denied by the hooks
- **Codex**: `--ask-for-approval on-request --sandbox workspace-write`（ワークスペース内はサンドボックスで自動、.git 書き込み等の昇格はプロンプト） / Inside the workspace the sandbox applies automatically; escalation, such as writing to `.git`, prompts for approval

## VM 入れ替え・再起動からの復旧 / Recovery from VM replacement or reboot

tmux セッション自体はマシンの再起動や VM 入れ替えでは残りません。そこでこのリポジトリでは、**boot_id の変化を検知してセッションを立て直す**仕組みを用意しています。

A tmux session itself does not survive a reboot or a VM replacement, so this repository adds a relaunch mechanism driven by the kernel `boot_id`:

- `agent-tmux.sh start` が、起動したセッションを台帳（`~/agent-runs/sessions-manifest.json`）に自動記録します（agent 種別・作業ディレクトリ・追加引数・boot_id）
- `vm-recover.sh` を1分間隔程度で定期実行します（cron、systemd timer、あるいは運用エージェントのスケジューラから）。boot_id が前回と変わっていなければ何もしません
- 変化を検知したら、直前の boot で生きていたセッションを台帳から同じ条件で立て直します。Claude Code と agy は `--continue` で直前の会話ごと再開し、Codex は新規起動します。復旧レポートは `~/agent-runs/last-recovery.md` に残ります
- 作業が終わったセッションは `agent-tmux.sh done <session>` で完了マークを付けると、セッションは残したまま復旧対象から外れます（解除は `undone`）。7日より古い台帳エントリは復活させずに破棄します

- `agent-tmux.sh start` records every launched session in a ledger (`~/agent-runs/sessions-manifest.json`: agent kind, workdir, extra args, boot_id).
- Run `vm-recover.sh` periodically (about once a minute, from cron, a systemd timer, or your orchestrator's scheduler). It does nothing while the boot_id is unchanged.
- On a change, it relaunches the sessions that were live under the previous boot with the same arguments — Claude Code and agy resume their previous conversation via `--continue`; Codex starts fresh. A report is written to `~/agent-runs/last-recovery.md`.
- Mark finished work with `agent-tmux.sh done <session>` to exclude it from recovery while keeping the session alive (`undone` reverses this). Ledger entries older than 7 days are dropped instead of revived.

マシン固有の復旧処理は、ローカル拡張に分離できます。`vm-recover.sh` と同じディレクトリか `~/bin` に実行可能な `vm-recover-local.sh` を置くと、毎回の実行時にそれも呼ばれます。たとえば「VM 入れ替えで消える場所にあるテスト用ツール一式を、ホーム側の永続コピーから戻す」「消えたシステムユーザーを作り直す」のような、そのマシンでしか意味のない復旧はここに書くのがおすすめです（冪等に書くこと。このファイルは共有リポジトリには入れません）。サンプルは `examples/vm-recover-local.example.sh` にあります。

Machine-specific fixups can be separated into a local extension: if an executable `vm-recover-local.sh` sits next to `vm-recover.sh` or in `~/bin`, it runs on every invocation. That is the place for recovery steps that only make sense on your machine — for example restoring a test-tool bundle that lives outside the persistent home directory from its persistent copy, or recreating a wiped system user. Keep it idempotent, and do not commit it to a shared repository. See `examples/vm-recover-local.example.sh`.

台帳の `chat_id` は任意の拡張フィールドです。統括エージェント（Muse など）が復旧報告の宛先を識別するために使うもので、人間が直接使う場合は空のままで問題ありません（環境変数 `AGENT_CHAT_ID` で渡します）。

The ledger's `chat_id` field is an optional extension: an orchestrating agent (such as Muse) uses it to route recovery reports. It can stay empty for direct human use (passed via the `AGENT_CHAT_ID` environment variable).

## 初回ダイアログについて / About the first-run dialogs

新しいディレクトリで起動すると、どちらのエージェントも初回だけ対話ダイアログを出します。これも `peek` と `keys` で処理できます。

When you launch in a new directory, both agents show interactive dialogs on the first run only. These can also be handled with `peek` and `keys`.

- Claude Code: テーマ選択 → セキュリティ注意（Enter）→ フォルダ信頼（**既定は「No, exit」側**なので `Down` → `Enter`）
- Codex: フォルダ信頼（「Trust and continue」が選択済みなので `Enter`）

- Claude Code: Theme selection → security notice (`Enter`) → folder trust (**the default is "No, exit"**, so press `Down` → `Enter`)
- Codex: Folder trust ("Trust and continue" is already selected, so press `Enter`)

信頼済みのディレクトリでは信頼ダイアログは出ません。

The trust dialog does not appear for directories that are already trusted.

## 安全モデル（guard-bash.py） / Safety model (guard-bash.py)

Claude Code の Bash は複合コマンドを `&&` / `;` / `|` で分割し、セグメント単位で判定します。

For Claude Code, Bash compound commands are split on `&&` / `;` / `|` and each segment is judged individually.

- **自動承認（allow）**: 全セグメントが許可リストに収まる場合のみ
  - git の読み取り（status / diff / log / show など）
  - リポジトリ内作業（add / commit / switch / checkout / fetch / pull / stash など）
  - feature ブランチへの push（`git push origin <branch>`、main/master は除く）
  - テスト・型チェック・lint（pnpm test、vitest、tsc、eslint、phpunit、pytest など）
  - 読み取り専用のシェルコマンド（ls / cat / grep / rg など）
- **拒否（deny）**: いずれかのセグメントが該当すれば全体を拒否
  - main / master への push、force push
  - `git reset --hard`、`git clean -f`、変更破棄系（checkout -- / restore）
  - `rm -rf`、`gh pr merge`、`wrangler deploy`、`sudo`
- **それ以外**: 何も返さず通常の承認プロンプトへ（tmux の画面で見て判断する）

- **Auto-approve (allow)**: Only when *every* segment is on the allowlist
  - Read-only git operations (status / diff / log / show, etc.)
  - In-repository work (add / commit / switch / checkout / fetch / pull / stash, etc.)
  - Pushes to feature branches (`git push origin <branch>`, excluding main/master)
  - Tests, type checks, and linters (pnpm test, vitest, tsc, eslint, phpunit, pytest, etc.)
  - Read-only shell commands (ls / cat / grep / rg, etc.)
- **Deny**: If any segment matches, the whole command is denied
  - Pushes to main / master, force pushes
  - `git reset --hard`, `git clean -f`, and change-discarding operations (checkout -- / restore)
  - `rm -rf`, `gh pr merge`, `wrangler deploy`, `sudo`
- **Everything else**: Returns nothing and falls through to the normal approval prompt (judge it by looking at the tmux screen)

「全部自動」でも「全部手動」でもなく、**頻出する安全な操作だけ自動化し、不可逆な操作は構造的に止め、残りは可視化する**のが狙いです。許可・拒否リストは `guard-bash.py` の `ALLOW_PATTERNS` / `DENY_PATTERNS` で調整できます。

The aim is neither "fully automatic" nor "fully manual", but to **automate only the frequent, safe operations, structurally block irreversible ones, and make the rest visible**. The allow/deny lists can be tuned via `ALLOW_PATTERNS` / `DENY_PATTERNS` in `guard-bash.py`.

Codex にはコマンド単位の PreToolUse hook に相当する仕組みがないため、保険は承認ポリシーとサンドボックスで寄せ、残りは tmux の可視性でカバーします。

Codex has no equivalent of a per-command PreToolUse hook, so its safety net relies on its approval policy and sandbox, with tmux visibility covering the rest.

## トラブルシューティング：Codex の新しいモデルが TUI に出ない / Troubleshooting: a newer model is missing from the Codex TUI

Codex の app-server デーモンは CLI とは**別管理のパッケージ**で、CLI を更新してもデーモンは古いまま残ります。デーモンが古いと、対話 TUI の `/model` 一覧が古い「サーバーのデフォルトモデル」に固定され、`~/.codex/models_cache.json` に載っている新モデル（例：gpt-6.3-astra）が表示されず、`-m` で強制しても `model_not_in_accessible_catalog` で弾かれます。一方 `codex exec -m <model>` は通るため、サーバー側のアカウント制限に見えますが、実際はローカルのデーモンの版が原因でした（実測：CLI 0.179.0 に対しデーモン 0.164.0-alpha.9）。

確認と直し方：

```bash
codex --version                       # CLI の版
codex app-server daemon version       # デーモンの版（appServerVersion）
codex/codex-update.sh                 # CLI とデーモンをまとめて更新・同期する
# または手動で:
codex app-server daemon update --from-cli -y
codex app-server daemon restart
```

回避策として `codex --no-daemon` 起動でも新モデルが使えます（このリポジトリのドライバは Codex を `--no-daemon` で起動します）。なお `daemon update --from-cli` はデーモンを CLI パッケージにピン留めします。通常の更新チャネルに戻すときは素の `codex app-server daemon update` を実行してください。

The Codex app-server daemon is a **separately managed package** from the CLI, and updating the CLI does not update it. A stale daemon pins the interactive TUI's `/model` list to an old "server's default models" set: newer models that are already in `~/.codex/models_cache.json` never appear, and forcing one with `-m` fails with `model_not_in_accessible_catalog` — while `codex exec -m <model>` works, which makes it look like a server-side account gate. Compare `codex --version` with `codex app-server daemon version`, then run `codex/codex-update.sh` (or the two `daemon` commands above) to sync them. Starting Codex with `--no-daemon` also bypasses the stale daemon; this repository's driver launches Codex that way.

## 注意点 / Notes and caveats

- tmux セッションはマシン再起動や VM 入れ替えでは残りませんが、`vm-recover.sh` の定期実行で台帳から自動で立て直せます（上記「VM 入れ替え・再起動からの復旧」参照）。Claude Code の会話記録は `~/.claude/projects/` にも残るので `--resume` でも復旧できます
- pane ログにはエージェントの出力がそのまま記録されます。機密情報を扱うタスクではログの取り扱いに注意してください
- hook は「保険」です。最終的な検証（テストの再実行、差分レビュー）は委任側の責任として別途行ってください

- tmux sessions do not survive a machine reboot or VM replacement, but running `vm-recover.sh` periodically relaunches them from the ledger automatically (see "Recovery from VM replacement or reboot" above). Claude Code's conversation records also remain in `~/.claude/projects/`, so you can recover with `--resume`.
- Pane logs record the agent's output verbatim. Handle the logs with care when a task involves confidential information.
- The hooks are a safety net. Final verification (re-running tests, reviewing diffs) remains the responsibility of the delegating side and should be done separately.

## ライセンス / License

MIT
