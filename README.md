# Hourly FVG Sweep - live dashboard

The Sentinel dashboard layout, fed by the **Hourly FVG Sweep EA** (HFS) through GitHub Pages.
No server: MT5 publishes the trades, GitHub stores them, the page reads them.

```
MT5 (HFS EA trades) --> HFS_Publisher service --> GitHub repo --> GitHub Pages --> index.html
```

## Files

| File | What it is |
|---|---|
| `index.html` | The dashboard: stats, growth chart, monthly calendar, trading journal. |
| `trades.html` | Full trade history, 20 per page, with net profit, win rate and profit factor. |
| `assets/config.js` | Accounts, currency and file prefix, shared by both pages. Edit this, not the pages. |
| `assets/style.css` | Shared styles. |
| `HFS_TradeCloseLog_Acc1.csv` | Closed trades, one row per closing deal. |
| `HFS_OpenTrades_Acc1.csv` | Positions open right now (feeds the OPEN TRADES card). |
| `.github/workflows/publish.yml` | Writes trades sent by MT5 (Dispatch mode) and deploys the site on every change. |
| `.github/scripts/apply_payload.py` | Used by the workflow. Skips duplicate trades and rejects anything that isn't plain trading text. |
| `mt5/HFS_Publisher.mq5` | MT5 **service** that publishes the trades. |
| `mt5/WebRequest_MethodProbe.mq5` | Script that tells you whether your MT5 can send PUT requests. |
| `auto_update.bat` | Only for Local mode: copies the CSVs from MT5 and pushes them with git. |

## One-time setup

### 1. The repository
1. Create a **public** repo on GitHub, e.g. `Hourly-FVG-Sweep`, and upload everything in this folder (including the `.github` folder).
2. **Settings -> Pages -> Build and deployment -> Source: GitHub Actions.**
3. Open the **Actions** tab, pick *Publish dashboard*, press **Run workflow**. The site appears at `https://monte-ntuli.github.io/Hourly-FVG-Sweep/`.

> The repo is public, so anyone can read the trade files. The publisher never writes your account number, only trades.

### 2. Pick how MT5 publishes
Run `mt5/WebRequest_MethodProbe.mq5` first (instructions at the top of the file).

| Mode (`InpMode`) | Use when | Needs |
|---|---|---|
| **GitHub workflow - POST new trades** (recommended) | Always works | Token, allowed URL |
| **GitHub Contents API - write files directly** | The probe shows `PUT PASS` | Token, allowed URL |
| **Local files only** | You'd rather push with git | `auto_update.bat` running, git signed in |

### 3. GitHub token (both GitHub modes)
GitHub -> Settings -> Developer settings -> **Fine-grained tokens** -> Generate:
- Repository access: **only this repo**
- Permissions: **Contents -> Read and write**
- Set an expiry date, and keep the token private. Anyone who has it can change this repo.

### 4. MT5
1. Copy `mt5/HFS_Publisher.mq5` to `MQL5\Services\` and compile it in MetaEditor.
2. Tools -> Options -> Expert Advisors -> **Allow WebRequest for listed URL** -> add `https://api.github.com`.
3. Navigator -> **Services** -> right-click *HFS_Publisher* -> **Add Service**. Set:
   - `InpAccountLogin` = your MT5 login number (**required** - the publisher pauses on any other login, so switching accounts never mixes trades)
   - `InpAccountKey` = `Acc1` (must match `ACCOUNTS` in `index.html`)
   - `InpMagics` = the EA's magic number (`880360` by default)
   - `InpMode`, `InpOwner`, `InpRepo`, `InpToken`
4. Start it. The Experts/Journal tab shows `[HFS-PUB] Started ...`, then `Sent 1 trade(s).` when a trade closes.

A closed trade shows on the site about 1-2 minutes after it closes (workflow + Pages deploy).

## Settings in `assets/config.js`

```js
const ACCOUNTS = [
    { key: 'Acc1', label: 'Account 1 (Main)' }
];
const CURRENCY = '$';     // 'R' for a rand account
const FILE_PREFIX = 'HFS';
```
Add an account by adding a line here and running a second publisher with that account's `InpAccountLogin` and the new `InpAccountKey`.

## Data format

`HFS_TradeCloseLog_<account>.csv`
```
ExitTime,Symbol,Direction,Lot,EntryPrice,ExitPrice,NetProfit,Result,EntryTime_Epoch,DealTicket
```
`NetProfit` includes swap, commission and fees. `DealTicket` lets the workflow skip duplicates.

`HFS_OpenTrades_<account>.csv` (newest first)
```
Time,Symbol,Type,Entry,SL,TP,EntryType
```
`EntryType` comes from the trade comment: `timed`, `timed sweep`, `sweep M5`, `sweep M15`.
