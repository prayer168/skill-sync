# Skill Sync：多台電腦自動同步技能

每台電腦都會自己去 GitHub 拉最新版的技能。你只要把新版推上 GitHub，學校桌機、家裡電腦、筆電就會自己跟上。

## 檔案

| 檔案 | 用途 |
|---|---|
| `skills.json` | 要同步哪些技能、放到哪些位置（**新增技能改這裡**） |
| `sync-skills.ps1` | 同步主程式 |
| `install-task.ps1` | 建立／移除 Windows 排程工作 `SkillSync` |
| `logs/` | 每天一個記錄檔 `sync-YYYYMMDD.log`（只留在本機，不上傳） |

## 同步規則

- 是 git 副本：有本機修改就先 `git stash -u`，再 `git pull --ff-only`
- 資料夾不存在：`git clone`
- 資料夾存在但不是 git 副本：先移到 `<agent>/skill_backups/`，再 `git clone`
- `copies`（例如 Codex 的 `youtube-publish`）：內容和來源不同時，舊版先移到 `skill_backups/`，再複製新版
- 備份一律放在 `~/.codex/skill_backups/`、`~/.claude/skill_backups/` 這種**和 skills 資料夾同一層**的位置，不會放進 skills 資料夾

## 新電腦設定（每台只要做一次）

1. 確認已安裝 Git for Windows。
2. 在 PowerShell 執行：

```
git clone https://github.com/prayer168/skill-sync.git "$HOME\skill-sync"
```

```
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\skill-sync\install-task.ps1"
```

排程會在每天 08:00 和登入時各跑一次。如果 08:00 時電腦沒開，開機後會補跑。

每次執行時，skill-sync 會先更新自己（`git pull --ff-only`），所以 `skills.json` 只要在一台電腦改好、推上 GitHub，其他電腦下次同步就會用新的清單。

## 手動立刻同步

```
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\skill-sync\sync-skills.ps1"
```

加上 `-DryRun` 只會列出要做的事，不會真的改檔。

## 新增一個技能

在 `skills.json` 的 `skills` 陣列加一筆，例如：

```json
{
  "name": "natural-science-kahoot-assessment",
  "repo": "https://github.com/prayer168/natural-science-kahoot-assessment.git",
  "targets": [
    "~/.claude/skills/natural-science-kahoot-assessment",
    "~/.codex/skills/natural-science-kahoot-assessment"
  ],
  "copies": []
}
```

改完推上 GitHub，其他電腦下次同步時會自動拿到：

```
git -C "$HOME\skill-sync" commit -am "Add natural-science-kahoot-assessment"
```

```
git -C "$HOME\skill-sync" push
```

## 移除排程

```
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\skill-sync\install-task.ps1" -Uninstall
```
