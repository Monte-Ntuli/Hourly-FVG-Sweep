//+------------------------------------------------------------------+
//|                                       WebRequest_MethodProbe.mq5 |
//|                                     Copyright 2026, Monte Ntuli  |
//|                                                                  |
//|  Which HTTP methods does THIS terminal's WebRequest accept?      |
//|  Sends GET, POST, PUT, PATCH and DELETE to httpbin.org, which     |
//|  echoes back the method it received.                              |
//|                                                                  |
//|  SETUP (once):                                                   |
//|    Tools -> Options -> Expert Advisors ->                        |
//|    tick "Allow WebRequest for listed URL" and add                 |
//|        https://httpbin.org                                        |
//|  RUN: drag this script onto any chart, then read the Experts tab. |
//|  Does not work in the Strategy Tester.                           |
//+------------------------------------------------------------------+
#property copyright "Copyright 2026, Monte Ntuli"
#property version   "1.00"
#property script_show_inputs

input string InpBaseUrl = "https://httpbin.org/anything"; // Echo endpoint
input int    InpTimeout = 10000;                          // Timeout per request (ms)

void Probe(const string method)
{
   string body    = "{\"probe\":\"" + method + "\"}";
   string headers = "Content-Type: application/json\r\nAccept: application/json\r\nUser-Agent: MT5-MethodProbe\r\n";

   char data[];
   char result[];
   string resultHeaders;

   // GET carries no body.
   int size = 0;
   if(method != "GET")
      size = StringToCharArray(body, data, 0, WHOLE_ARRAY, CP_UTF8) - 1;   // drop the trailing \0
   ArrayResize(data, MathMax(size, 0));

   ResetLastError();
   int code = WebRequest(method, InpBaseUrl, headers, InpTimeout, data, result, resultHeaders);

   if(code == -1)
   {
      int err = GetLastError();
      string hint = (err == 4051) ? "method rejected by the terminal (ERR_INVALID_FUNCTION_PARAMVALUE)"
                  : (err == 4014) ? "URL not in the allowed list, or called from an indicator"
                  : (err >= 5200 && err <= 5203) ? "network / URL problem - check the allowed list and the address"
                  : "see the error code";
      PrintFormat("%-7s FAIL  error %d - %s", method, err, hint);
      return;
   }

   // httpbin echoes "method": "PUT" etc. Confirm the server saw the right one.
   string text = CharArrayToString(result, 0, WHOLE_ARRAY, CP_UTF8);
   bool echoed = (StringFind(text, "\"method\": \"" + method + "\"") >= 0) ||
                 (StringFind(text, "\"method\":\"" + method + "\"") >= 0);
   bool bodyOk = (method == "GET") || (StringFind(text, "probe") >= 0);

   PrintFormat("%-7s %s  HTTP %d  server saw %s%s",
               method,
               (code >= 200 && code < 300 && echoed) ? "PASS" : "CHECK",
               code,
               echoed ? method : "a DIFFERENT method",
               bodyOk ? "" : "  (request body did not arrive)");
}

void OnStart()
{
   Print("---------- WebRequest method probe ----------");
   PrintFormat("Terminal build %d, target %s", (int)TerminalInfoInteger(TERMINAL_BUILD), InpBaseUrl);

   string methods[] = {"GET", "POST", "PUT", "PATCH", "DELETE"};
   for(int i = 0; i < ArraySize(methods); i++)
      Probe(methods[i]);

   Print("PUT = PASS     -> GitHub Contents API can update trades.json directly.");
   Print("PUT = FAIL     -> use POST /repos/{owner}/{repo}/dispatches + a GitHub Actions workflow.");
   Print("----------------------------------------------");
}
//+------------------------------------------------------------------+
