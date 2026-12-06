//+------------------------------------------------------------------+
//|                                                HFS_Publisher.mq5 |
//|                                     Copyright 2026, Monte Ntuli  |
//|                              https://montesolutions.netlify.app/ |
//|                                                                  |
//|  Publishes the Hourly FVG Sweep EA's trades to the GitHub Pages   |
//|  dashboard. Runs as an MT5 SERVICE - no chart, and it never       |
//|  touches or slows down the trading EA.                            |
//|                                                                  |
//|  Every InpPollSeconds it reads the account history and open       |
//|  positions for the EA's magic number(s) and builds two files:     |
//|    <prefix>_TradeCloseLog_<account>.csv  one row per closed deal  |
//|    <prefix>_OpenTrades_<account>.csv     what is open right now   |
//|  Both are always written to the terminal's Common\Files folder.   |
//|                                                                  |
//|  Then, by InpMode:                                               |
//|    LOCAL    nothing else - auto_update.bat pushes them with git   |
//|    PUT      writes the files straight into the repo through the   |
//|             GitHub Contents API (needs WebRequest PUT - check     |
//|             with WebRequest_MethodProbe.mq5 first)                |
//|    DISPATCH POSTs new trades to /dispatches; the repo's workflow  |
//|             (.github/workflows/publish.yml) writes the files.     |
//|             POST only, so it works whatever the probe says.       |
//|                                                                  |
//|  SETUP                                                           |
//|   1. Copy to MQL5\Services\, compile in MetaEditor.               |
//|   2. PUT / DISPATCH: Tools -> Options -> Expert Advisors ->       |
//|      allow WebRequest for  https://api.github.com                 |
//|   3. Navigator -> Services -> right-click -> Add Service, fill in |
//|      the inputs, then Start.                                      |
//|  v1.10: InpAccountLogin locks the publisher to ONE MT5 login.     |
//|  Switch the terminal to another account and it pauses instead of  |
//|  sending that account's trades under InpAccountKey.               |
//|  The token is a fine-grained GitHub token for THIS repo only,     |
//|  permission "Contents: Read and write". Never share it.           |
//+------------------------------------------------------------------+
#property service
#property copyright   "Copyright 2026, Monte Ntuli"
#property link        "https://montesolutions.netlify.app/"
#property version     "1.10"
#property description "Publishes HFS EA trades to the GitHub Pages dashboard."

enum ENUM_PUB_MODE
{
   PUB_LOCAL    = 0,   // Local files only (auto_update.bat pushes them)
   PUB_PUT      = 1,   // GitHub Contents API - write files directly (needs PUT)
   PUB_DISPATCH = 2    // GitHub workflow - POST new trades (works without PUT)
};

input group "=== What to publish ==="
input long          InpAccountLogin   = 0;           // MT5 login number this publisher belongs to (REQUIRED - other logins are ignored)
input string        InpAccountKey     = "Acc1";      // Account key (must match ACCOUNTS in index.html)
input string        InpMagics         = "880360";    // Magic numbers, comma separated (empty = every EA, never manual trades)
input string        InpFilePrefix     = "HFS";       // File prefix (must match FILE_PREFIX in index.html)
input int           InpHistoryDays    = 365;         // Days of history in the closed-trades file
input bool          InpPublishOpen    = true;        // Also publish open positions

input group "=== Where to publish ==="
input ENUM_PUB_MODE InpMode           = PUB_LOCAL;   // Publish mode
input string        InpOwner          = "monte-ntuli";   // GitHub owner
input string        InpRepo           = "Hourly-FVG-Sweep"; // GitHub repository
input string        InpBranch         = "main";      // Branch GitHub Pages is built from
input string        InpToken          = "";          // GitHub fine-grained token (Contents: read & write)

input group "=== Timing ==="
input int           InpPollSeconds    = 30;          // Check for changes every N seconds
input int           InpOpenEveryMin   = 5;           // Open positions: send stop/target changes at most every N minutes
input int           InpMaxRowsPerSend = 40;          // Dispatch: rows per request (keeps the payload small)

//====================================================================
//  STATE
//====================================================================
ulong    g_magics[];
string   g_closedName = "";
string   g_openName   = "";

string   g_lastLocalClosed = "";
string   g_lastLocalOpen   = "";

string   g_pubClosed      = "";   // content last accepted by GitHub (PUT mode)
string   g_pubOpen        = "";
string   g_pubOpenTickets = "";   // ticket list of the last published open snapshot
datetime g_pubOpenTime    = 0;
string   g_shaClosed      = "";   // blob sha of each file in the repo (PUT mode)
string   g_shaOpen        = "";

string   g_lastError      = "";
datetime g_lastErrorTime  = 0;
bool     g_putRejected    = false;

//====================================================================
//  SMALL HELPERS
//====================================================================
void Log(const string msg)
{
   Print("[HFS-PUB] ", msg);
}

// Errors repeat every poll; print each distinct one, or the same one at most every 10 minutes.
void LogError(const string msg)
{
   if(msg == g_lastError && (long)TimeLocal() - (long)g_lastErrorTime < 600) return;
   g_lastError     = msg;
   g_lastErrorTime = TimeLocal();
   Print("[HFS-PUB] ERROR: ", msg);
}

void ClearError()
{
   if(g_lastError != "") Log("Recovered - publishing again.");
   g_lastError = "";
}

// Keep a field safe for a comma-separated file and for the dashboard,
// which accepts letters, digits, space and . _ : + - / # ( ) only.
string CleanField(string s)
{
   string out = "";
   int n = StringLen(s);
   for(int i = 0; i < n; i++)
   {
      ushort c = StringGetCharacter(s, i);
      bool ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
                c == ' ' || c == '.' || c == '_' || c == ':' || c == '+' || c == '-' ||
                c == '/' || c == '#' || c == '(' || c == ')';
      out += ok ? ShortToString(c) : " ";
   }
   StringTrimLeft(out);
   StringTrimRight(out);
   if(StringLen(out) > 64) out = StringSubstr(out, 0, 64);
   return(out);
}

bool ValidName(const string s)
{
   int n = StringLen(s);
   if(n < 1 || n > 32) return(false);
   for(int i = 0; i < n; i++)
   {
      ushort c = StringGetCharacter(s, i);
      if(!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_' || c == '-'))
         return(false);
   }
   return(true);
}

bool ParseMagics()
{
   ArrayFree(g_magics);
   string parts[];
   int n = StringSplit(InpMagics, ',', parts);
   for(int i = 0; i < n; i++)
   {
      string p = parts[i];
      StringTrimLeft(p);
      StringTrimRight(p);
      if(p == "") continue;
      long v = StringToInteger(p);
      if(v <= 0)
      {
         Log("Magic number '" + p + "' is not valid.");
         return(false);
      }
      int k = ArraySize(g_magics);
      ArrayResize(g_magics, k + 1);
      g_magics[k] = (ulong)v;
   }
   return(true);
}

// Empty list = every EA. Magic 0 (manual trades) is never published.
bool MagicWanted(const long magic)
{
   if(magic <= 0) return(false);
   int n = ArraySize(g_magics);
   if(n == 0) return(true);
   for(int i = 0; i < n; i++)
      if(g_magics[i] == (ulong)magic) return(true);
   return(false);
}

int SymDigits(const string sym)
{
   long d = 0;
   if(SymbolInfoInteger(sym, SYMBOL_DIGITS, d) && d >= 0) return((int)d);
   return(5);
}

int LotDigits(const string sym)
{
   double step = 0.0;
   if(!SymbolInfoDouble(sym, SYMBOL_VOLUME_STEP, step) || step <= 0.0) return(2);
   int d = 0;
   while(d < 8 && MathAbs(step * MathPow(10.0, d) - MathRound(step * MathPow(10.0, d))) > 1e-8) d++;
   return(d);
}

string Dir(const long dealType)
{
   if(dealType == DEAL_TYPE_BUY)  return("BUY");
   if(dealType == DEAL_TYPE_SELL) return("SELL");
   return("OTHER");
}

// "HFS timed sweep" -> "timed sweep"
string EntryTypeFromComment(string c)
{
   string pre = InpFilePrefix + " ";
   if(StringFind(c, pre) == 0) c = StringSubstr(c, StringLen(pre));
   c = CleanField(c);
   return(c == "" ? "-" : c);
}

//====================================================================
//  BUILD THE TWO FILES
//====================================================================
//+------------------------------------------------------------------+
//| Closed trades: one row per closing deal (a partial close is its   |
//| own row). Net profit = profit + swap + commission + fee of the    |
//| closing deal, plus this deal's share of the opening commission.   |
//+------------------------------------------------------------------+
string BuildClosed(ulong &maxTicket)
{
   maxTicket = 0;
   string csv = "ExitTime,Symbol,Direction,Lot,EntryPrice,ExitPrice,NetProfit,Result,EntryTime_Epoch,DealTicket\n";

   datetime to   = TimeCurrent() + 86400;
   datetime from = (datetime)((long)to - ((long)InpHistoryDays * 86400 + 86400));
   if(!HistorySelect(from, to)) return("");

   int total = HistoryDealsTotal();

   // Opening deals, keyed by position id.
   long     inPos[];
   long     inMagic[];
   long     inType[];
   double   inPrice[];
   double   inVol[];
   double   inComm[];
   datetime inTime[];
   ArrayResize(inPos, 0, total);

   for(int i = 0; i < total; i++)
   {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0) continue;
      if(HistoryDealGetInteger(d, DEAL_ENTRY) != DEAL_ENTRY_IN) continue;
      int k = ArraySize(inPos);
      ArrayResize(inPos, k + 1, total);   ArrayResize(inMagic, k + 1, total);
      ArrayResize(inType, k + 1, total);  ArrayResize(inPrice, k + 1, total);
      ArrayResize(inVol, k + 1, total);   ArrayResize(inComm, k + 1, total);
      ArrayResize(inTime, k + 1, total);
      inPos[k]   = HistoryDealGetInteger(d, DEAL_POSITION_ID);
      inMagic[k] = HistoryDealGetInteger(d, DEAL_MAGIC);
      inType[k]  = HistoryDealGetInteger(d, DEAL_TYPE);
      inPrice[k] = HistoryDealGetDouble(d, DEAL_PRICE);
      inVol[k]   = HistoryDealGetDouble(d, DEAL_VOLUME);
      inComm[k]  = HistoryDealGetDouble(d, DEAL_COMMISSION);
      inTime[k]  = (datetime)HistoryDealGetInteger(d, DEAL_TIME);
   }

   int nIn = ArraySize(inPos);

   for(int i = 0; i < total; i++)
   {
      ulong d = HistoryDealGetTicket(i);
      if(d == 0) continue;
      long entry = HistoryDealGetInteger(d, DEAL_ENTRY);
      if(entry != DEAL_ENTRY_OUT && entry != DEAL_ENTRY_OUT_BY && entry != DEAL_ENTRY_INOUT) continue;

      long posId = HistoryDealGetInteger(d, DEAL_POSITION_ID);
      int  j = -1;
      for(int k = 0; k < nIn; k++)
         if(inPos[k] == posId) { j = k; break; }

      // The opening deal may be older than the history window: fall back to
      // the closing deal's own magic, and its opposite side for the direction.
      long magic = (j >= 0) ? inMagic[j] : HistoryDealGetInteger(d, DEAL_MAGIC);
      if(!MagicWanted(magic)) continue;

      string   sym     = HistoryDealGetString(d, DEAL_SYMBOL);
      long     exType  = HistoryDealGetInteger(d, DEAL_TYPE);
      string   dir     = (j >= 0) ? Dir(inType[j])
                                  : (exType == DEAL_TYPE_SELL ? "BUY" : (exType == DEAL_TYPE_BUY ? "SELL" : "OTHER"));
      double   vol     = HistoryDealGetDouble(d, DEAL_VOLUME);
      double   exPrice = HistoryDealGetDouble(d, DEAL_PRICE);
      datetime exTime  = (datetime)HistoryDealGetInteger(d, DEAL_TIME);

      double net = HistoryDealGetDouble(d, DEAL_PROFIT) +
                   HistoryDealGetDouble(d, DEAL_SWAP) +
                   HistoryDealGetDouble(d, DEAL_COMMISSION) +
                   HistoryDealGetDouble(d, DEAL_FEE);
      if(j >= 0 && inVol[j] > 0.0)
         net += inComm[j] * MathMin(vol / inVol[j], 1.0);

      int    dg     = SymDigits(sym);
      string result = (net > 0.0) ? "WIN" : (net < 0.0 ? "LOSS" : "BE");

      csv += StringFormat("%s,%s,%s,%s,%s,%s,%.2f,%s,%I64d,%I64u\n",
                          TimeToString(exTime, TIME_DATE | TIME_SECONDS),
                          CleanField(sym),
                          dir,
                          DoubleToString(vol, LotDigits(sym)),
                          (j >= 0) ? DoubleToString(inPrice[j], dg) : "0",
                          DoubleToString(exPrice, dg),
                          net,
                          result,
                          (j >= 0) ? (long)inTime[j] : (long)0,
                          d);
      if(d > maxTicket) maxTicket = d;
   }
   return(csv);
}

//+------------------------------------------------------------------+
//| Open positions, newest first (the dashboard's "latest open trade" |
//| card shows the first row). "tickets" returns the position list so |
//| a new or closed position can be sent at once, while stop moves    |
//| from the trailing stop wait for InpOpenEveryMin.                  |
//+------------------------------------------------------------------+
string BuildOpen(string &tickets)
{
   tickets = "";
   string   rows[];
   datetime times[];

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong t = PositionGetTicket(i);
      if(t == 0 || !PositionSelectByTicket(t)) continue;
      if(!MagicWanted(PositionGetInteger(POSITION_MAGIC))) continue;

      string   sym = PositionGetString(POSITION_SYMBOL);
      int      dg  = SymDigits(sym);
      datetime tm  = (datetime)PositionGetInteger(POSITION_TIME);
      double   sl  = PositionGetDouble(POSITION_SL);
      double   tp  = PositionGetDouble(POSITION_TP);

      string row = StringFormat("%s,%s,%s,%s,%s,%s,%s",
                                TimeToString(tm, TIME_DATE | TIME_SECONDS),
                                CleanField(sym),
                                (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? "BUY" : "SELL",
                                DoubleToString(PositionGetDouble(POSITION_PRICE_OPEN), dg),
                                (sl > 0.0) ? DoubleToString(sl, dg) : "-",
                                (tp > 0.0) ? DoubleToString(tp, dg) : "-",
                                EntryTypeFromComment(PositionGetString(POSITION_COMMENT)));

      // Insert sorted, newest first.
      int n = ArraySize(rows);
      ArrayResize(rows, n + 1);
      ArrayResize(times, n + 1);
      int k = n;
      while(k > 0 && times[k - 1] < tm)
      {
         rows[k]  = rows[k - 1];
         times[k] = times[k - 1];
         k--;
      }
      rows[k]  = row;
      times[k] = tm;
      tickets += IntegerToString((long)t) + ";";
   }

   string csv = "Time,Symbol,Type,Entry,SL,TP,EntryType\n";
   for(int i = 0; i < ArraySize(rows); i++) csv += rows[i] + "\n";
   return(csv);
}

//====================================================================
//  LOCAL FILES (Common\Files)
//====================================================================
bool WriteLocal(const string name, const string content)
{
   int h = FileOpen(name, FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON | FILE_SHARE_READ, 0, CP_UTF8);
   if(h == INVALID_HANDLE)
   {
      LogError(StringFormat("cannot write %s in Common\\Files (error %d)", name, GetLastError()));
      return(false);
   }
   FileWriteString(h, content);
   FileClose(h);
   return(true);
}

//====================================================================
//  GITHUB
//====================================================================
string JsonEscape(const string s)
{
   string out = s;
   StringReplace(out, "\\", "\\\\");
   StringReplace(out, "\"", "\\\"");
   StringReplace(out, "\r", "");
   StringReplace(out, "\n", "\\n");
   StringReplace(out, "\t", "\\t");
   return(out);
}

// First  "key": "value"  in a JSON text. Enough for GitHub's replies.
string JsonFirstString(const string json, const string key)
{
   int p = StringFind(json, "\"" + key + "\"");
   if(p < 0) return("");
   p = StringFind(json, ":", p);
   if(p < 0) return("");
   p = StringFind(json, "\"", p);
   if(p < 0) return("");
   int e = StringFind(json, "\"", p + 1);
   if(e < 0) return("");
   return(StringSubstr(json, p + 1, e - p - 1));
}

string Base64(const string text)
{
   uchar src[], key[], dst[];
   int n = StringToCharArray(text, src, 0, WHOLE_ARRAY, CP_UTF8);
   if(n > 0) ArrayResize(src, n - 1);                 // drop the trailing 0
   if(CryptEncode(CRYPT_BASE64, src, key, dst) <= 0) return("");
   string b = CharArrayToString(dst, 0, WHOLE_ARRAY, CP_ACP);
   StringReplace(b, "\r", "");
   StringReplace(b, "\n", "");
   return(b);
}

//+------------------------------------------------------------------+
//| One request to api.github.com. Returns the HTTP status, or -1 if  |
//| WebRequest itself failed (then "werr" holds GetLastError()).      |
//+------------------------------------------------------------------+
int GitHub(const string method, const string path, const string body, string &reply, int &werr)
{
   reply = "";
   werr  = 0;
   string url = "https://api.github.com" + path;
   string headers = "Authorization: Bearer " + InpToken + "\r\n" +
                    "Accept: application/vnd.github+json\r\n" +
                    "X-GitHub-Api-Version: 2022-11-28\r\n" +
                    "User-Agent: HFS-Publisher\r\n" +
                    "Content-Type: application/json\r\n";

   char data[], result[];
   if(body != "")
   {
      int n = StringToCharArray(body, data, 0, WHOLE_ARRAY, CP_UTF8);
      if(n > 0) ArrayResize(data, n - 1);
   }

   string respHeaders;
   ResetLastError();
   int code = WebRequest(method, url, headers, 20000, data, result, respHeaders);
   if(code == -1)
   {
      werr = GetLastError();
      return(-1);
   }
   reply = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
   return(code);
}

string WebRequestHint(const int werr, const string method)
{
   if(werr == 4014) return("WebRequest is not allowed for https://api.github.com - add it in Tools -> Options -> Expert Advisors");
   if(werr == 4051) return("this terminal's WebRequest rejected the " + method + " method");
   if(werr >= 5200 && werr <= 5203) return(StringFormat("network error %d - check the internet connection and the allowed URL list", werr));
   return(StringFormat("WebRequest error %d", werr));
}

string HttpHint(const int code, const string reply)
{
   string m = JsonFirstString(reply, "message");
   if(code == 401) return("401 - the token is wrong or has expired");
   if(code == 403) return("403 - the token lacks 'Contents: Read and write' on this repo" + (m != "" ? " (" + m + ")" : ""));
   if(code == 404) return("404 - repo not found, or the token cannot see it. Check InpOwner / InpRepo");
   if(code == 422) return("422 - GitHub refused the request" + (m != "" ? ": " + m : ""));
   return(StringFormat("HTTP %d%s", code, m != "" ? " - " + m : ""));
}

// Current blob sha of a file in the repo. "" if it does not exist yet.
bool FetchSha(const string file, string &sha)
{
   sha = "";
   string reply;
   int werr;
   int code = GitHub("GET", "/repos/" + InpOwner + "/" + InpRepo + "/contents/" + file + "?ref=" + InpBranch, "", reply, werr);
   if(code == -1) { LogError("reading " + file + ": " + WebRequestHint(werr, "GET")); return(false); }
   if(code == 404) return(true);                       // new file
   if(code != 200) { LogError("reading " + file + ": " + HttpHint(code, reply)); return(false); }
   sha = JsonFirstString(reply, "sha");
   return(sha != "");
}

//+------------------------------------------------------------------+
//| PUT mode: write a whole file into the repo. Each call is one      |
//| commit, which also redeploys the site.                            |
//+------------------------------------------------------------------+
bool PutFile(const string file, const string content, string &sha)
{
   if(g_putRejected) return(false);

   for(int attempt = 0; attempt < 2; attempt++)
   {
      if(sha == "" && !FetchSha(file, sha)) return(false);

      string b64 = Base64(content);
      if(b64 == "" && content != "") { LogError("base64 encoding failed"); return(false); }

      string body = "{\"message\":\"" + JsonEscape(InpFilePrefix + ": update " + file) + "\"," +
                    "\"branch\":\"" + JsonEscape(InpBranch) + "\"," +
                    "\"content\":\"" + b64 + "\"" +
                    (sha != "" ? ",\"sha\":\"" + sha + "\"" : "") + "}";

      string reply;
      int werr;
      int code = GitHub("PUT", "/repos/" + InpOwner + "/" + InpRepo + "/contents/" + file, body, reply, werr);

      if(code == -1)
      {
         if(werr == 4051)
         {
            g_putRejected = true;
            LogError("this terminal cannot send PUT requests. Switch InpMode to 'GitHub workflow - POST new trades'.");
         }
         else
            LogError("writing " + file + ": " + WebRequestHint(werr, "PUT"));
         return(false);
      }
      if(code == 200 || code == 201)
      {
         sha = JsonFirstString(reply, "sha");          // the file's new blob sha comes first
         return(true);
      }
      if(code == 409 || (code == 422 && attempt == 0))
      {
         sha = "";                                     // someone else changed the file: re-read and retry once
         continue;
      }
      LogError("writing " + file + ": " + HttpHint(code, reply));
      return(false);
   }
   return(false);
}

//+------------------------------------------------------------------+
//| DISPATCH mode: one POST to /dispatches. GitHub answers 204.       |
//+------------------------------------------------------------------+
bool Dispatch(const string eventType, const string field, const string text)
{
   string body = "{\"event_type\":\"" + eventType + "\"," +
                 "\"client_payload\":{" +
                 "\"account\":\"" + JsonEscape(InpAccountKey) + "\"," +
                 "\"prefix\":\""  + JsonEscape(InpFilePrefix) + "\"," +
                 "\"" + field + "\":\"" + JsonEscape(text) + "\"}}";
   string reply;
   int werr;
   int code = GitHub("POST", "/repos/" + InpOwner + "/" + InpRepo + "/dispatches", body, reply, werr);
   if(code == -1) { LogError("sending " + eventType + ": " + WebRequestHint(werr, "POST")); return(false); }
   if(code == 204 || code == 200) return(true);
   LogError("sending " + eventType + ": " + HttpHint(code, reply));
   return(false);
}

// Highest closing-deal ticket already sent in DISPATCH mode. Kept in a
// terminal global variable so a restart does not resend everything.
string SentKey()
{
   return(StringFormat("HFSPUB_%I64d_%s_%s_SENT", AccountInfoInteger(ACCOUNT_LOGIN), InpFilePrefix, InpAccountKey));
}

ulong RowTicket(const string row)
{
   int p = StringFind(row, ",");
   int last = -1;
   while(p >= 0) { last = p; p = StringFind(row, ",", p + 1); }
   if(last < 0) return(0);
   return((ulong)StringToInteger(StringSubstr(row, last + 1)));
}

bool DispatchNewTrades(const string closedCsv)
{
   string key = SentKey();
   ulong sent = GlobalVariableCheck(key) ? (ulong)GlobalVariableGet(key) : (ulong)0;

   string lines[];
   int n = StringSplit(closedCsv, '\n', lines);

   string batch = "";
   int    inBatch = 0;
   ulong  batchMax = sent;

   for(int i = 1; i < n; i++)                         // line 0 is the header
   {
      if(lines[i] == "") continue;
      ulong t = RowTicket(lines[i]);
      if(t <= sent) continue;

      batch += lines[i] + "\n";
      inBatch++;
      if(t > batchMax) batchMax = t;

      if(inBatch >= InpMaxRowsPerSend)
      {
         if(!Dispatch("hfs_trades", "rows", batch)) return(false);
         GlobalVariableSet(key, (double)batchMax);
         Log(StringFormat("Sent %d trade(s).", inBatch));
         batch = ""; inBatch = 0;
      }
   }

   if(inBatch > 0)
   {
      if(!Dispatch("hfs_trades", "rows", batch)) return(false);
      GlobalVariableSet(key, (double)batchMax);
      Log(StringFormat("Sent %d trade(s).", inBatch));
   }
   return(true);
}

//====================================================================
//  ONE CYCLE
//====================================================================
//+------------------------------------------------------------------+
//| Account lock (v1.10). The terminal can be switched to another     |
//| login while this service keeps running. Without this check the    |
//| other account's whole history was published under InpAccountKey.  |
//| Now nothing is read, written or sent unless the terminal is on    |
//| InpAccountLogin. Publishing resumes by itself on switching back.  |
//+------------------------------------------------------------------+
bool g_paused = false;

bool OnRightAccount()
{
   long login = AccountInfoInteger(ACCOUNT_LOGIN);
   if(login == InpAccountLogin)
   {
      if(g_paused)
      {
         g_paused = false;
         Log(StringFormat("Back on account %I64d - publishing again as '%s'.", login, InpAccountKey));
      }
      return(true);
   }
   if(!g_paused)
   {
      g_paused = true;
      Log(StringFormat("PAUSED: the terminal is logged into %I64d, but this publisher belongs to %I64d ('%s'). "
                       "Nothing is published until you switch back. To publish this account too, add a second "
                       "service with its own InpAccountLogin and a new InpAccountKey (e.g. Acc2).",
                       login, InpAccountLogin, InpAccountKey));
   }
   return(false);
}

void Cycle()
{
   if(!OnRightAccount()) return;

   ulong  maxTicket = 0;
   string closedCsv = BuildClosed(maxTicket);
   if(closedCsv == "") return;                         // history not ready yet

   string openTickets = "";
   string openCsv     = InpPublishOpen ? BuildOpen(openTickets) : "";

   // 1. Local copies, always.
   if(closedCsv != g_lastLocalClosed && WriteLocal(g_closedName, closedCsv)) g_lastLocalClosed = closedCsv;
   if(InpPublishOpen && openCsv != g_lastLocalOpen && WriteLocal(g_openName, openCsv)) g_lastLocalOpen = openCsv;

   if(InpMode == PUB_LOCAL) return;

   // Open positions: a new or closed position goes out at once; a moved
   // stop or target waits for InpOpenEveryMin, so the trailing stop does
   // not create a commit every few seconds.
   bool sendOpen = InpPublishOpen && openCsv != g_pubOpen &&
                   (openTickets != g_pubOpenTickets ||
                    (long)TimeLocal() - (long)g_pubOpenTime >= (long)InpOpenEveryMin * 60);

   bool ok = true;

   if(InpMode == PUB_PUT)
   {
      if(closedCsv != g_pubClosed)
      {
         if(PutFile(g_closedName, closedCsv, g_shaClosed)) { g_pubClosed = closedCsv; Log("Closed trades updated on GitHub."); }
         else ok = false;
      }
      if(sendOpen)
      {
         if(PutFile(g_openName, openCsv, g_shaOpen))
         {
            g_pubOpen = openCsv; g_pubOpenTickets = openTickets; g_pubOpenTime = TimeLocal();
            Log("Open positions updated on GitHub.");
         }
         else ok = false;
      }
   }
   else // PUB_DISPATCH
   {
      if(!DispatchNewTrades(closedCsv)) ok = false;
      if(sendOpen)
      {
         if(Dispatch("hfs_open", "csv", openCsv))
         {
            g_pubOpen = openCsv; g_pubOpenTickets = openTickets; g_pubOpenTime = TimeLocal();
            Log("Open positions sent.");
         }
         else ok = false;
      }
   }

   if(ok) ClearError();
}

//====================================================================
//  SERVICE ENTRY POINT
//====================================================================
void OnStart()
{
   if(!ValidName(InpAccountKey) || !ValidName(InpFilePrefix))
   {
      Log("InpAccountKey and InpFilePrefix may use letters, digits, _ and - only (1-32 characters).");
      return;
   }
   if(!ParseMagics()) return;
   if(InpAccountLogin <= 0)
   {
      Log(StringFormat("Set InpAccountLogin to the MT5 login this publisher belongs to (the terminal is on %I64d now). "
                       "Trades from any other login are never published.", AccountInfoInteger(ACCOUNT_LOGIN)));
      return;
   }
   if(InpPollSeconds < 5 || InpHistoryDays < 1 || InpOpenEveryMin < 0 || InpMaxRowsPerSend < 1)
   {
      Log("Check the timing inputs: poll >= 5 s, history >= 1 day, rows per send >= 1.");
      return;
   }
   if(InpMode != PUB_LOCAL && (InpToken == "" || InpOwner == "" || InpRepo == ""))
   {
      Log("GitHub modes need InpOwner, InpRepo and InpToken.");
      return;
   }

   g_closedName = InpFilePrefix + "_TradeCloseLog_" + InpAccountKey + ".csv";
   g_openName   = InpFilePrefix + "_OpenTrades_"    + InpAccountKey + ".csv";

   string modeTxt = (InpMode == PUB_LOCAL) ? "local files only"
                  : (InpMode == PUB_PUT)   ? "GitHub Contents API (PUT) -> " + InpOwner + "/" + InpRepo
                  :                          "GitHub workflow (POST /dispatches) -> " + InpOwner + "/" + InpRepo;
   Log(StringFormat("Started. Publishing login %I64d only, as '%s' (terminal is on %I64d now), magic %s, mode: %s.",
                    InpAccountLogin, InpAccountKey, AccountInfoInteger(ACCOUNT_LOGIN),
                    (InpMagics == "") ? "any EA" : InpMagics, modeTxt));
   Log("Local copies: " + TerminalInfoString(TERMINAL_COMMONDATA_PATH) + "\\Files\\" + g_closedName);

   while(!IsStopped())
   {
      Cycle();
      for(int s = 0; s < InpPollSeconds && !IsStopped(); s++)
         Sleep(1000);
   }
   Log("Stopped.");
}
//+------------------------------------------------------------------+
