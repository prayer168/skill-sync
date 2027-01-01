# Skill Sync：多台電腦自動同步技能

每台電腦都會自己去 GitHub 拉最新版的技能。你只要把新版推上 GitHub，學校桌機、家裡電腦、筆電就會自己跟上。

## 檔案

| 檔案 | 用途 |
|---|---|
| `skills.json` | 要同步哪些技能、放到哪些位置（**新增技能改這裡**） |
| `sync-skills.ps1` | 同步主程式 |
| `install-task.ps1` | 建立／移除 Windows 排程工作 `SkillSync` |
| `backup-skills.ps1` | 備份本機技能（可加 GitHub 技能）到 Google Drive 資料夾 |
| `daily-sync.ps1` | 每日總控：先更新，到期時再備份（給 Codex 排程呼叫） |
| `logs/` | 每天一個記錄檔 `sync-YYYYMMDD.log`（只留在本機，不上傳） |

## 同步規則

- 是 git 副本：`git pull --ff-only`；有本機修改時**保留原樣、不更新**，並在記錄檔標示 `[WARN]`
- 資料夾不存在：`git clone`
- 資料夾存在但不是 git 副本：先移到 `<agent>/skill_backups/`，再 `git clone`
- 獨立版 `video-editing-workflow` 由其自身儲存庫更新至 Codex、Claude Code 與共用技能目錄。它包含自己的參考文件，請保留完整套件。
- 舊名稱的安裝可在本機 `~/.config/skill-sync/existing-targets.json` 以 JSON 陣列列出。每項的 `source` 填已設定的技能名稱，`target` 填現有安裝的家目錄相對路徑。只處理符合來源且位於 main 的 Git 目錄，有修改時沿用保留規則。勿提交本機設定。
- `youtube-publish` 的獨立副本涵蓋 Claude Code、共用技能、Codex 及 Gemini。設定 `publishedSubdir` 時，只從核對過的 GitHub 主分支匯出該子目錄，不複製工作目錄中的未提交設定、快取或上傳片段。無法確認來源時保留原版。
- `copies` 內容有差異時先備份舊版，再複製新版。比對略過 Python 快取。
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

## 和 skill-sync-backup 的分工

| 工具 | 方向 | 用途 |
|---|---|---|
| skill-sync（本工具） | GitHub → 每台電腦 | 每天自動拉最新版 |
| skill-sync-backup（Codex 技能） | 本機 → GitHub、G: 槽 | 推送新版、做 ZIP 備份 |

- 用 skill-sync-backup 的 `-Mode Push -Force` 推送成功後，它會自動把該技能加進這裡的 `skills.json` 並推上 GitHub，其他電腦隔天就會拿到。
- 本機 `skill_backups/` 只放「被覆蓋前」的暫時備份，可以定期清掉；長期備份是 G: 槽上的 ZIP。
- skill-sync-backup 的 Pull 模式只在手動、單次需要時用；每天的同步交給 skill-sync。

## 更新加備份（主要電腦）

```
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\skill-sync\daily-sync.ps1"
```

- 每次都會更新技能。週日，或距上次備份滿 7 天時（上次不完整則滿 3 天重試），再把 Codex、Claude Code、Antigravity 和帳號內全部 GitHub 技能備份到 Google Drive。
- 備份會逐檔核對 SHA-256，只新增資料夾，不刪除舊備份。憑證類檔案（例如 `.env`）不會放進本程式產生的 ZIP。
- 結束碼：`0` 正常、`1` 有失敗、`2` 完成但有需要注意的事。摘要在 `logs/daily-latest.json`。
- 非主要電腦加上 `-LocalOnly`，只備份本機技能。
- 只確認檔案已寫進雲端硬碟資料夾，上傳由 Google Drive 程式完成。
- GitHub 備份需要已登入的 `gh`，以及 Codex 裡的 `skill-sync-backup` 技能。

立刻備份一次：

```
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\skill-sync\backup-skills.ps1" -IncludeGitHub
```

## 移除排程

```
powershell -NoProfile -ExecutionPolicy Bypass -File "$HOME\skill-sync\install-task.ps1" -Uninstall
```

## 私人技能

使用擁有者的 GitHub CLI 帳號登入後，預設清單會從私人儲存庫的 blackbear-skill-sync 主題取得最多 100 個套件。僅為已核對的根目錄技能加上該主題。名稱須符合技能資料夾名稱。同步 Codex 與 Claude Code，保留既有非 Git 目錄、修改中副本及來源不符的副本。移除主題不會刪除本機檔案。

## 本機登錄的既有安裝

預設排程會讀取使用者家目錄下的 .config/skill-sync。existing-targets.json 用於已存在的 Git 工作區，會核對來源和 main 分支。packages.json 用於已核對過的非 Git 套件，須安裝 Python 3.10+ 及 Codex 版 skill-sync-backup。未登錄的電腦維持原流程。兩份設定和 packages-latest.json 結果都只留本機。

packages.json 是陣列，每筆包含 platform（C、A、L、G 分別代表 Codex、共用、Claude Code、Gemini）、name、repo、sub、commit、source、installed、alias 和 protected。source 與 installed 使用 sync_all 的目錄指紋，分別記錄已核對的來源和安裝內容。alias 代表安裝時調整技能名稱。protected 代表保留本機客製。只登錄已審查且與 Git 目標不重疊的套件。

使用 -DryRun 預覽。來源更新時必須能快轉，安裝內容也必須符合已登錄指紋。遇到本機修改、降版、名稱變動或受保護的差異會保留原檔。更新前先將舊版保存在對應平台的 skill_backups。程式只從 GitHub 讀取，絕不回推本機內容。

啟用 alias 時另填原始名稱 source_name。無明確遠端來源時可在同一陣列登錄只有 platform、name 和 compare_only 為 true 的多份同名安裝，僅比對各份內容，有差異就提醒，絕不回寫。
