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
| `claude/hooks/guard-bash.py` | Claude Code 用 PreToolUse hook。安全なコマンドは自動承認、危険な操作は拒否、それ以外は通常プロンプト / PreToolUse hook for Claude Code: auto-approves safe commands, denies dangerous operations, and falls through to the normal prompt for everything else |
| `claude/hooks/log-tool.py` | PostToolUse で全ツール実行を記録、Stop で完了イベントを記録 / Records every tool call via PostToolUse, and completion events on Stop |
| `claude/settings.example.json` | 上記 hook の配線例（`~/.claude/settings.json` 用） / Example wiring for the hooks above (for `~/.claude/settings.json`) |
| `codex/notify-agent.py` | Codex の `notify` 受け口。ターン完了イベントを記録 / Handler for Codex's `notify`; records turn-completion events |
| `codex/codex-update.sh` | Codex CLI と app-server デーモンをまとめて更新する / Updates the Codex CLI and its app-server daemon together (see the troubleshooting section below) |
| `codex/config.example.toml` | Codex 側の設定例 / Example configuration for Codex |
| `examples/brief.example.md` | 委任ブリーフ（作業指示書）の雛形 / Template for a delegation brief (work instructions) |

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

- tmux セッションはマシン再起動や VM 入れ替えでは残りません。ただし Claude Code の会話記録は `~/.claude/projects/` に残るので `--resume` で復旧できます
- pane ログにはエージェントの出力がそのまま記録されます。機密情報を扱うタスクではログの取り扱いに注意してください
- hook は「保険」です。最終的な検証（テストの再実行、差分レビュー）は委任側の責任として別途行ってください

- tmux sessions do not survive a machine reboot or VM replacement. However, Claude Code's conversation records remain in `~/.claude/projects/`, so you can recover with `--resume`.
- Pane logs record the agent's output verbatim. Handle the logs with care when a task involves confidential information.
- The hooks are a safety net. Final verification (re-running tests, reviewing diffs) remains the responsibility of the delegating side and should be done separately.

## ライセンス / License

MIT
