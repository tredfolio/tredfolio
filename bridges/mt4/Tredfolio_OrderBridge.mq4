//+------------------------------------------------------------------+
//|                                     Tredfolio_OrderBridge.mq4 |
//|                                   Tredfolio Official ReadOnly |
//|     100% 只读订单同步桥接插件 (零 DLL / 零网络 / 零下单权限)       |
//+------------------------------------------------------------------+
#property copyright "Tredfolio"
#property link      "https://tredfolio.com"
#property version   "1.34"
#property strict
#property description "Tredfolio 官方只读订单、实时报价与标准 K 线桥接插件 (MT4 版)"
#property description "安全承诺：绝对只读、零 DLL、零 WebRequest、零下单函数。"
#property description "仅通过 MetaQuotes 官方 FILE_COMMON 沙盒输出订单、报价与 K 线 JSON。"

//--- 输入参数
input int              InpHistoryDays           = 30;                 // 同步最近 N 天已平仓订单
input int              InpSyncIntervalSec       = 2;                  // 自动检测与静默刷新间隔 (秒)
input bool             InpIncludeOpenOrders     = true;               // 是否同时导出当前持仓订单
input bool             InpFallbackCurrentSpread = false;              // 无历史点差记录时回退使用当前点差
input bool             InpExportQuotes          = true;               // 导出实时盘面报价 (供虚空做单自动判定止盈止损)
input bool             InpExportBars            = true;               // 导出多周期标准 K 线数据 (供免截图历史匹配与自动抓图)
input int              InpBarsCount             = 600;                // 每周期导出最近 N 根 K 线 (默认 600，支持 72~50000；上万根可能增加终端内存与卡顿)
input ENUM_BASE_CORNER InpPanelCorner           = CORNER_LEFT_LOWER;  // 图表按钮所在角落

//--- 协议与路径常量 (全部位于官方 FILE_COMMON 沙盒内)
#define BRIDGE_PROTOCOL     "TradingNotes.OrderBridge.v1"
#define QUOTE_PROTOCOL      "TradingNotes.QuoteFeed.v1"
#define BARS_PROTOCOL       "TradingNotes.CandleFeed.v1"
#define BRIDGE_PLATFORM     "MT4"
#define BRIDGE_ROOT_DIR     "TradingNotes"
#define BRIDGE_ORDERS_DIR   "TradingNotes\\orders"
#define BRIDGE_QUOTES_DIR   "TradingNotes\\quotes"
#define BRIDGE_BARS_DIR     "TradingNotes\\bars"
#define BRIDGE_CACHE_DIR    "TradingNotes\\cache"
#define MAX_QUOTE_SYMBOLS   40
#define MAX_BAR_SYMBOLS     16
#define TPL_CHART_REL_PATH  "\\Files\\TradingNotes\\chart_template"
#define TPL_LOCAL_FILE_PATH "TradingNotes\\chart_template.tpl"
#define TPL_COMMON_PATH     "TradingNotes\\chart_template.tpl"

//--- 图表克制小按钮对象名
#define UI_PREFIX           "TN_OB_"
#define BTN_SYNC            "TN_OB_BtnSync"
#define BTN_TPL             "TN_OB_BtnTpl"
#define LBL_STATUS          "TN_OB_LblStatus"

//--- 做单时刻点差缓存结构
struct SpreadCacheItem
{
   long     ticket;
   int      spreadPoints;
   datetime capturedAt;
};

//--- 全局状态变量
SpreadCacheItem g_spreadCache[];
int             g_historyDays       = 30;
int             g_syncIntervalSec   = 5;
string          g_lastSignature     = "";
bool            g_pendingSync       = false;
datetime        g_lastSyncLocalTime = 0;
datetime        g_lastBarsLocalTime = 0;

//+------------------------------------------------------------------+
//| 根据 K 线缓存深度自动调节刷新频率，避免大深度导出拖慢终端            |
//+------------------------------------------------------------------+
int GetBarsExportIntervalSec()
{
   if(InpBarsCount > 5000)
      return 180;
   if(InpBarsCount > 1200)
      return 60;
   return 20;
}

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
   g_historyDays     = (InpHistoryDays < 1) ? 30 : InpHistoryDays;
   g_syncIntervalSec = (InpSyncIntervalSec < 1) ? 5 : InpSyncIntervalSec;

   EnsureCommonFolders();
   LoadSpreadCache();
   CreatePanelObjects();

   if(CaptureOpenOrderSpreads())
      SaveSpreadCache();

   SyncOrdersToJson(false);
   if(InpExportQuotes)
      ExportQuotesToJson();
   if(InpExportBars)
   {
      ExportBarsToJson();
      g_lastBarsLocalTime = TimeLocal();
   }
   g_lastSignature = BuildStateSignature();
   g_pendingSync   = false;

   EventSetTimer(g_syncIntervalSec);
   Print("Tredfolio 只读桥接插件 (MT4 v1.33) 已启动。账户: ", AccountNumber(),
         " | 同步窗口: 最近 ", g_historyDays, " 天 | 自动检测: 每 ", g_syncIntervalSec, " 秒",
         " | 实时报价: ", InpExportQuotes ? "开启" : "关闭",
         " | K线深度: ", InpBarsCount, " 根 (每 ", GetBarsExportIntervalSec(), " 秒刷新)");
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   EventKillTimer();
   SaveSpreadCache();
   DeletePanelObjects();
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//| 仅做轻量持仓巡检：首次发现新持仓时立刻锁存做单时刻点差               |
//+------------------------------------------------------------------+
void OnTick()
{
   if(CaptureOpenOrderSpreads())
   {
      SaveSpreadCache();
      g_pendingSync = true;
      if(TimeLocal() - g_lastSyncLocalTime >= 1)
      {
         SyncOrdersToJson(false);
         g_lastSignature = BuildStateSignature();
         g_pendingSync   = false;
      }
   }
}

//+------------------------------------------------------------------+
//| Timer function                                                   |
//| 每 N 秒静默检测开仓/平仓/止损止盈变更，并同步推送实时盘面报价        |
//+------------------------------------------------------------------+
void OnTimer()
{
   bool foundNewSpread = CaptureOpenOrderSpreads();
   if(foundNewSpread)
      SaveSpreadCache();

   string currentSig = BuildStateSignature();
   if(foundNewSpread || g_pendingSync || currentSig != g_lastSignature)
   {
      SyncOrdersToJson(false);
      g_lastSignature = currentSig;
      g_pendingSync   = false;
   }

   if(InpExportQuotes)
      ExportQuotesToJson();

   if(InpExportBars && (TimeLocal() - g_lastBarsLocalTime >= GetBarsExportIntervalSec()))
   {
      ExportBarsToJson();
      g_lastBarsLocalTime = TimeLocal();
   }
}

//+------------------------------------------------------------------+
//| ChartEvent function                                              |
//+------------------------------------------------------------------+
void OnChartEvent(const int id,
                  const long &lparam,
                  const double &dparam,
                  const string &sparam)
{
   if(id != CHARTEVENT_OBJECT_CLICK)
      return;

   if(sparam == BTN_SYNC)
   {
      ObjectSetInteger(0, BTN_SYNC, OBJPROP_STATE, false);
      if(CaptureOpenOrderSpreads())
         SaveSpreadCache();
      SyncOrdersToJson(true);
      if(InpExportQuotes)
         ExportQuotesToJson();
      if(InpExportBars)
      {
         ExportBarsToJson();
         g_lastBarsLocalTime = TimeLocal();
      }
      g_lastSignature = BuildStateSignature();
      g_pendingSync   = false;
      ChartRedraw(0);
   }
   else if(sparam == BTN_TPL)
   {
      ObjectSetInteger(0, BTN_TPL, OBJPROP_STATE, false);
      ExportChartTemplate();
      ChartRedraw(0);
   }
}

//+------------------------------------------------------------------+
//| 创建 FILE_COMMON 沙盒目录                                         |
//+------------------------------------------------------------------+
void EnsureCommonFolders()
{
   FolderCreate(BRIDGE_ROOT_DIR, FILE_COMMON);
   FolderCreate(BRIDGE_ORDERS_DIR, FILE_COMMON);
   FolderCreate(BRIDGE_QUOTES_DIR, FILE_COMMON);
   FolderCreate(BRIDGE_BARS_DIR, FILE_COMMON);
   FolderCreate(BRIDGE_CACHE_DIR, FILE_COMMON);
}

//+------------------------------------------------------------------+
//| 获取当前账户 JSON 输出路径 (相对 FILE_COMMON)                      |
//+------------------------------------------------------------------+
string GetOrdersJsonPath()
{
   return BRIDGE_ORDERS_DIR + "\\orders_" + IntegerToString(AccountNumber()) + ".json";
}

//+------------------------------------------------------------------+
//| 获取临时暂存 JSON 路径 (置于 cache 目录，避免干扰 orders 目录监听)  |
//+------------------------------------------------------------------+
string GetOrdersTempJsonPath()
{
   return BRIDGE_CACHE_DIR + "\\orders_" + IntegerToString(AccountNumber()) + ".json.tmp";
}

//+------------------------------------------------------------------+
//| 获取实时报价快照输出路径 (相对 FILE_COMMON)                        |
//+------------------------------------------------------------------+
string GetQuotesJsonPath()
{
   return BRIDGE_QUOTES_DIR + "\\quotes_" + IntegerToString(AccountNumber()) + ".json";
}

//+------------------------------------------------------------------+
//| 获取实时报价临时暂存路径 (置于 cache 目录，原子移动防半截读取)      |
//+------------------------------------------------------------------+
string GetQuotesTempJsonPath()
{
   return BRIDGE_CACHE_DIR + "\\quotes_" + IntegerToString(AccountNumber()) + ".json.tmp";
}

string GetBarsJsonPath()
{
   return BRIDGE_BARS_DIR + "\\bars_" + IntegerToString(AccountNumber()) + ".json";
}

string GetBarsTempJsonPath()
{
   return BRIDGE_CACHE_DIR + "\\bars_" + IntegerToString(AccountNumber()) + ".json.tmp";
}

//+------------------------------------------------------------------+
//| 获取点差缓存文件路径 (置于 cache 目录，避免被当作订单文件扫描)       |
//+------------------------------------------------------------------+
string GetSpreadCachePath()
{
   return BRIDGE_CACHE_DIR + "\\spread_cache_" + IntegerToString(AccountNumber()) + ".dat";
}

//+------------------------------------------------------------------+
//| 获取券商/服务器名称                                                |
//+------------------------------------------------------------------+
string GetBrokerName()
{
   string srv = AccountServer();
   if(StringLen(srv) > 0)
      return srv;
   string comp = AccountCompany();
   if(StringLen(comp) > 0)
      return comp;
   return "UnknownBroker";
}

//+------------------------------------------------------------------+
//| 获取品种小数位数                                                   |
//+------------------------------------------------------------------+
int GetSymbolDigits(const string sym)
{
   int d = (int)SymbolInfoInteger(sym, SYMBOL_DIGITS);
   if(d > 0)
      return d;
   d = (int)MarketInfo(sym, MODE_DIGITS);
   if(d >= 0)
      return d;
   return 5;
}

//+------------------------------------------------------------------+
//| 获取品种最小报价单位 (Point)                                       |
//+------------------------------------------------------------------+
double GetSymbolPoint(const string sym)
{
   double pt = SymbolInfoDouble(sym, SYMBOL_POINT);
   if(pt > 0.0 && MathIsValidNumber(pt))
      return pt;
   pt = MarketInfo(sym, MODE_POINT);
   if(pt > 0.0 && MathIsValidNumber(pt))
      return pt;
   int d = GetSymbolDigits(sym);
   return MathPow(10.0, -d);
}

//+------------------------------------------------------------------+
//| 获取品种当前实时点差 (单位：Points；不可用返回 -1)                   |
//+------------------------------------------------------------------+
int GetCurrentSpreadPoints(const string sym)
{
   if(StringLen(sym) == 0)
      return -1;

   double bid = SymbolInfoDouble(sym, SYMBOL_BID);
   double ask = SymbolInfoDouble(sym, SYMBOL_ASK);
   if(bid <= 0.0 || ask <= 0.0)
   {
      SymbolSelect(sym, true);
      bid = SymbolInfoDouble(sym, SYMBOL_BID);
      ask = SymbolInfoDouble(sym, SYMBOL_ASK);
   }

   int sp = (int)SymbolInfoInteger(sym, SYMBOL_SPREAD);
   if(sp > 0)
      return sp;

   if(bid > 0.0 && ask > 0.0)
   {
      int mkSp = (int)MarketInfo(sym, MODE_SPREAD);
      if(mkSp >= 0)
         return mkSp;
      return sp; // 允许零点差 ECN 账户返回 0
   }
   return -1;
}

//+------------------------------------------------------------------+
//| 计算盈亏点数 (四舍五入为整数点数)                                  |
//+------------------------------------------------------------------+
long CalcPnlPoints(const string sym, const bool isBuy, const double entryPrice, const double exitPrice)
{
   if(!MathIsValidNumber(entryPrice) || !MathIsValidNumber(exitPrice))
      return 0;
   double pt = GetSymbolPoint(sym);
   if(pt <= 0.0)
      return 0;
   double diff = isBuy ? (exitPrice - entryPrice) : (entryPrice - exitPrice);
   return (long)MathRound(diff / pt);
}

//+------------------------------------------------------------------+
//| 查找已缓存的做单时刻点差 (-1 表示未记录)                            |
//+------------------------------------------------------------------+
int FindCachedSpread(const long ticket)
{
   int total = ArraySize(g_spreadCache);
   for(int i = 0; i < total; i++)
   {
      if(g_spreadCache[i].ticket == ticket)
         return g_spreadCache[i].spreadPoints;
   }
   return -1;
}

//+------------------------------------------------------------------+
//| 记录新持仓开仓时刻的点差                                           |
//+------------------------------------------------------------------+
bool RecordSpreadIfMissing(const long ticket, const string sym)
{
   if(ticket <= 0)
      return false;
   if(FindCachedSpread(ticket) >= 0)
      return false;

   int sp = GetCurrentSpreadPoints(sym);
   if(sp < 0)
      return false;

   int n = ArraySize(g_spreadCache);
   if(ArrayResize(g_spreadCache, n + 1, 64) < n + 1)
      return false;

   g_spreadCache[n].ticket       = ticket;
   g_spreadCache[n].spreadPoints = sp;
   g_spreadCache[n].capturedAt   = TimeCurrent();
   return true;
}

//+------------------------------------------------------------------+
//| 扫描当前所有持仓订单，捕获首次出现订单的实时点差                     |
//+------------------------------------------------------------------+
bool CaptureOpenOrderSpreads()
{
   bool added = false;
   int total = OrdersTotal();
   for(int i = 0; i < total; i++)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      int type = OrderType();
      if(type != OP_BUY && type != OP_SELL)
         continue;
      if(RecordSpreadIfMissing((long)OrderTicket(), OrderSymbol()))
         added = true;
   }
   return added;
}

//+------------------------------------------------------------------+
//| 清理过旧的点差缓存记录，防止文件无限膨胀                            |
//+------------------------------------------------------------------+
void PruneSpreadCache()
{
   int keepDays = MathMax(g_historyDays + 30, 90);
   datetime cutoff = TimeCurrent() - (datetime)(keepDays * 86400);
   int total = ArraySize(g_spreadCache);
   int writeIdx = 0;
   for(int i = 0; i < total; i++)
   {
      if(g_spreadCache[i].capturedAt <= 0 || g_spreadCache[i].capturedAt >= cutoff)
      {
         if(writeIdx != i)
            g_spreadCache[writeIdx] = g_spreadCache[i];
         writeIdx++;
      }
   }
   if(writeIdx < total)
      ArrayResize(g_spreadCache, writeIdx, 64);
}

//+------------------------------------------------------------------+
//| 从 FILE_COMMON 加载持久化点差缓存                                  |
//+------------------------------------------------------------------+
void LoadSpreadCache()
{
   ArrayResize(g_spreadCache, 0, 64);
   string path = GetSpreadCachePath();
   int h = FileOpen(path, FILE_READ | FILE_TXT | FILE_ANSI | FILE_COMMON, 0, CP_UTF8);
   if(h == INVALID_HANDLE)
      return;

   while(!FileIsEnding(h))
   {
      string line = FileReadString(h);
      if(StringLen(line) == 0)
         continue;
      string parts[];
      int cnt = StringSplit(line, ',', parts);
      if(cnt < 2)
         continue;
      long ticket = StringToInteger(parts[0]);
      int sp      = (int)StringToInteger(parts[1]);
      datetime ts = (cnt >= 3) ? (datetime)StringToInteger(parts[2]) : TimeCurrent();
      if(ticket <= 0 || sp < 0)
         continue;
      if(FindCachedSpread(ticket) >= 0)
         continue;
      int n = ArraySize(g_spreadCache);
      if(ArrayResize(g_spreadCache, n + 1, 64) >= n + 1)
      {
         g_spreadCache[n].ticket       = ticket;
         g_spreadCache[n].spreadPoints = sp;
         g_spreadCache[n].capturedAt   = ts;
      }
   }
   FileClose(h);
   PruneSpreadCache();
}

//+------------------------------------------------------------------+
//| 将点差缓存持久化到 FILE_COMMON                                     |
//+------------------------------------------------------------------+
void SaveSpreadCache()
{
   PruneSpreadCache();
   EnsureCommonFolders();
   string path = GetSpreadCachePath();
   int h = FileOpen(path, FILE_WRITE | FILE_TXT | FILE_ANSI | FILE_COMMON, 0, CP_UTF8);
   if(h == INVALID_HANDLE)
      return;

   int total = ArraySize(g_spreadCache);
   for(int i = 0; i < total; i++)
   {
      string line = IntegerToString(g_spreadCache[i].ticket) + "," +
                    IntegerToString(g_spreadCache[i].spreadPoints) + "," +
                    IntegerToString((long)g_spreadCache[i].capturedAt);
      FileWriteString(h, line + "\n");
   }
   FileClose(h);
}

//+------------------------------------------------------------------+
//| 生成轻量订单状态指纹，用于检测 5 秒内是否有开仓/平仓/改单           |
//+------------------------------------------------------------------+
string BuildStateSignature()
{
   int openCount = 0;
   long openTicketSum = 0;
   double openRiskSum = 0.0;

   int totalOpen = OrdersTotal();
   for(int i = 0; i < totalOpen; i++)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      int type = OrderType();
      if(type != OP_BUY && type != OP_SELL)
         continue;
      openCount++;
      openTicketSum += OrderTicket();
      openRiskSum   += OrderStopLoss() + OrderTakeProfit() + OrderLots();
   }

   int totalHist = OrdersHistoryTotal();
   long lastHistTicket = 0;
   datetime lastHistClose = 0;
   for(int i = totalHist - 1; i >= 0; i--)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_HISTORY))
         continue;
      int type = OrderType();
      if(type != OP_BUY && type != OP_SELL)
         continue;
      lastHistTicket = OrderTicket();
      lastHistClose  = OrderCloseTime();
      break;
   }

   return IntegerToString(openCount) + "|" +
          IntegerToString(openTicketSum) + "|" +
          DoubleToString(openRiskSum, 5) + "|" +
          IntegerToString(totalHist) + "|" +
          IntegerToString(lastHistTicket) + "|" +
          IntegerToString((long)lastHistClose);
}

//+------------------------------------------------------------------+
//| 严格 JSON 字符串转义 (UTF-8 安全)                                  |
//+------------------------------------------------------------------+
string JsonEscape(const string text)
{
   int len = StringLen(text);
   if(len == 0)
      return "";

   string out = "";
   for(int i = 0; i < len; i++)
   {
      ushort ch = StringGetCharacter(text, i);
      if(ch == '"')       out += "\\\"";
      else if(ch == '\\') out += "\\\\";
      else if(ch == 8)    out += "\\b";
      else if(ch == 12)   out += "\\f";
      else if(ch == '\n') out += "\\n";
      else if(ch == '\r') out += "\\r";
      else if(ch == '\t') out += "\\t";
      else if(ch < 32)    out += StringFormat("\\u%04X", ch);
      else                out += ShortToString(ch);
   }
   return out;
}

//+------------------------------------------------------------------+
//| 时间格式化：YYYY-MM-DD HH:MM:SS                                    |
//+------------------------------------------------------------------+
string FormatDateTimeSpace(const datetime t)
{
   if(t <= 0)
      return "";
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return StringFormat("%04d-%02d-%02d %02d:%02d:%02d",
                       dt.year, dt.mon, dt.day, dt.hour, dt.min, dt.sec);
}

//+------------------------------------------------------------------+
//| 时间格式化：YYYY-MM-DDTHH:MM:SS (ISO)                              |
//+------------------------------------------------------------------+
string FormatDateTimeIso(const datetime t)
{
   if(t <= 0)
      return "";
   MqlDateTime dt;
   TimeToStruct(t, dt);
   return StringFormat("%04d-%02d-%02dT%02d:%02d:%02d",
                       dt.year, dt.mon, dt.day, dt.hour, dt.min, dt.sec);
}

//+------------------------------------------------------------------+
//| 安全浮点转字符串                                                   |
//+------------------------------------------------------------------+
string SafeDoubleStr(const double val, const int digits)
{
   if(!MathIsValidNumber(val))
      return "0";
   return DoubleToString(val, digits);
}

//+------------------------------------------------------------------+
//| 手数格式化 (常规保留 2 位，超微手保留 4 位)                         |
//+------------------------------------------------------------------+
string FormatLotsStr(const double lots)
{
   if(!MathIsValidNumber(lots) || lots <= 0.0)
      return "0.00";
   if(MathAbs(lots * 100.0 - MathRound(lots * 100.0)) > 0.0001)
      return DoubleToString(lots, 4);
   return DoubleToString(lots, 2);
}

//+------------------------------------------------------------------+
//| 以纯 UTF-8 (无 BOM) 分块写入二进制文件句柄                          |
//+------------------------------------------------------------------+
bool WriteUtf8Chunk(const int handle, const string text)
{
   if(handle == INVALID_HANDLE)
      return false;
   if(StringLen(text) == 0)
      return true;

   uchar bytes[];
   int count = StringToCharArray(text, bytes, 0, WHOLE_ARRAY, CP_UTF8);
   if(count <= 0)
      return false;
   if(bytes[count - 1] == 0)
      count--;
   if(count <= 0)
      return true;

   return (FileWriteArray(handle, bytes, 0, count) == (uint)count);
}

//+------------------------------------------------------------------+
//| 构造单笔订单 JSON 对象字符串                                       |
//+------------------------------------------------------------------+
string GetChartTimeframeCode()
{
   switch(Period())
   {
      case PERIOD_M1:  return "M1";
      case PERIOD_M5:  return "M5";
      case PERIOD_M15: return "M15";
      case PERIOD_M30: return "M30";
      case PERIOD_H1:  return "H1";
      case PERIOD_H4:  return "H4";
      case PERIOD_D1:  return "D1";
      case PERIOD_W1:  return "W1";
      case PERIOD_MN1: return "MN1";
      default:         return "M" + IntegerToString(Period());
   }
}

string BuildOrderJsonItem(const long ticket,
                          const string sym,
                          const string broker,
                          const bool isClosed,
                          const bool isBuy,
                          const double lots,
                          const double entryPrice,
                          const double exitPrice,
                          const double sl,
                          const double tp,
                          const double netPnl,
                          const datetime entryTime,
                          const datetime exitTime,
                          const long magic,
                          const string comment)
{
   int digits = GetSymbolDigits(sym);
   long pnlPts = CalcPnlPoints(sym, isBuy, entryPrice, exitPrice);

   // 解析点差：优先使用做单时刻缓存的真实点差
   int spreadVal = FindCachedSpread(ticket);
   string spreadJson = "null";
   string spreadSource = "unavailable";

   if(spreadVal >= 0)
   {
      spreadJson   = IntegerToString(spreadVal);
      spreadSource = "captured";
   }
   else if(!isClosed || InpFallbackCurrentSpread)
   {
      int refSp = GetCurrentSpreadPoints(sym);
      if(refSp >= 0)
      {
         spreadJson   = IntegerToString(refSp);
         spreadSource = isClosed ? "current_reference" : "captured";
      }
   }

   string direction = isBuy ? "BUY" : "SELL";
   string chartTf   = GetChartTimeframeCode();
   string execMode  = (magic == 0) ? "manual" : "ea";
   string statusStr = isClosed ? "closed" : "open";
   string slStr     = (sl > 0.0 && MathIsValidNumber(sl)) ? SafeDoubleStr(sl, digits) : "0";
   string tpStr     = (tp > 0.0 && MathIsValidNumber(tp)) ? SafeDoubleStr(tp, digits) : "0";
   string exitAtStr = isClosed ? FormatDateTimeSpace(exitTime) : "";

   string json = "    {\n";
   json += "      \"ticketId\": \"" + IntegerToString(ticket) + "\",\n";
   json += "      \"symbol\": \"" + JsonEscape(sym) + "\",\n";
   json += "      \"broker\": \"" + JsonEscape(broker) + "\",\n";
   json += "      \"account\": \"" + IntegerToString(AccountNumber()) + "\",\n";
   json += "      \"platform\": \"" + BRIDGE_PLATFORM + "\",\n";
   json += "      \"timeframe\": \"" + chartTf + "\",\n";
   json += "      \"status\": \"" + statusStr + "\",\n";
   json += "      \"direction\": \"" + direction + "\",\n";
   json += "      \"lots\": " + FormatLotsStr(lots) + ",\n";
   json += "      \"entryPrice\": " + SafeDoubleStr(entryPrice, digits) + ",\n";
   json += "      \"exitPrice\": " + SafeDoubleStr(exitPrice, digits) + ",\n";
   json += "      \"stopLoss\": " + slStr + ",\n";
   json += "      \"takeProfit\": " + tpStr + ",\n";
   json += "      \"spreadPoints\": " + spreadJson + ",\n";
   json += "      \"spreadSource\": \"" + spreadSource + "\",\n";
   json += "      \"pnlPoints\": " + IntegerToString(pnlPts) + ",\n";
   json += "      \"realizedPnl\": " + SafeDoubleStr(netPnl, 2) + ",\n";
   json += "      \"entryAt\": \"" + FormatDateTimeSpace(entryTime) + "\",\n";
   json += "      \"exitAt\": \"" + exitAtStr + "\",\n";
   json += "      \"magicNumber\": " + IntegerToString(magic) + ",\n";
   json += "      \"executionMode\": \"" + execMode + "\",\n";
   json += "      \"comment\": \"" + JsonEscape(comment) + "\"\n";
   json += "    }";
   return json;
}

//+------------------------------------------------------------------+
//| 导出最近 N 天已平仓订单 + 当前持仓订单到统一账户快照 JSON            |
//+------------------------------------------------------------------+
bool SyncOrdersToJson(const bool isManualTrigger)
{
   EnsureCommonFolders();

   string targetPath = GetOrdersJsonPath();
   string tmpPath    = GetOrdersTempJsonPath();
   int handle = FileOpen(tmpPath, FILE_WRITE | FILE_BIN | FILE_COMMON);
   if(handle == INVALID_HANDLE)
   {
      int err = GetLastError();
      UpdateStatusLabel("同步失败 (错误码 " + IntegerToString(err) + ")", clrOrangeRed);
      Print("Tredfolio 写入临时文件失败: ", tmpPath, " err=", err);
      return false;
   }

   string broker  = GetBrokerName();
   string account = IntegerToString(AccountNumber());
   datetime nowLocal = TimeLocal();
   datetime fromTime = TimeCurrent() - (datetime)(g_historyDays * 86400);

   string header = "{\n";
   header += "  \"protocol\": \"" + BRIDGE_PROTOCOL + "\",\n";
   header += "  \"platform\": \"" + BRIDGE_PLATFORM + "\",\n";
   header += "  \"chartTimeframe\": \"" + GetChartTimeframeCode() + "\",\n";
   header += "  \"broker\": \"" + JsonEscape(broker) + "\",\n";
   header += "  \"account\": \"" + JsonEscape(account) + "\",\n";
   header += "  \"accountInfo\": {\n";
   header += "    \"isDemo\": " + (IsDemo() ? "true" : "false") + ",\n";
   header += "    \"currency\": \"" + JsonEscape(AccountCurrency()) + "\",\n";
   header += "    \"balance\": " + DoubleToString(AccountBalance(), 2) + ",\n";
   header += "    \"equity\": " + DoubleToString(AccountEquity(), 2) + ",\n";
   header += "    \"leverage\": " + IntegerToString(AccountLeverage()) + "\n";
   header += "  },\n";
   header += "  \"exportedAt\": \"" + FormatDateTimeIso(nowLocal) + "\",\n";
   header += "  \"orders\": [\n";

   bool writeOk = WriteUtf8Chunk(handle, header);
   int exportedCount = 0;
   int closedCount   = 0;
   int openCount     = 0;

   // 1. 导出最近 N 天已平仓历史订单
   int histTotal = OrdersHistoryTotal();
   for(int i = histTotal - 1; i >= 0 && writeOk; i--)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_HISTORY))
         continue;

      int type = OrderType();
      if(type != OP_BUY && type != OP_SELL)
         continue;

      datetime closeTime = OrderCloseTime();
      if(closeTime < fromTime)
         continue;

      double netPnl = OrderProfit() + OrderSwap() + OrderCommission();
      string item = BuildOrderJsonItem((long)OrderTicket(),
                                       OrderSymbol(),
                                       broker,
                                       true,
                                       (type == OP_BUY),
                                       OrderLots(),
                                       OrderOpenPrice(),
                                       OrderClosePrice(),
                                       OrderStopLoss(),
                                       OrderTakeProfit(),
                                       netPnl,
                                       OrderOpenTime(),
                                       closeTime,
                                       (long)OrderMagicNumber(),
                                       OrderComment());
      if(exportedCount > 0)
         writeOk = writeOk && WriteUtf8Chunk(handle, ",\n");
      writeOk = writeOk && WriteUtf8Chunk(handle, item);
      exportedCount++;
      closedCount++;
   }

   // 2. 导出当前持仓订单
   if(InpIncludeOpenOrders && writeOk)
   {
      int openTotal = OrdersTotal();
      for(int i = 0; i < openTotal && writeOk; i++)
      {
         if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
            continue;

         int type = OrderType();
         if(type != OP_BUY && type != OP_SELL)
            continue;

         double netPnl = OrderProfit() + OrderSwap() + OrderCommission();
         string item = BuildOrderJsonItem((long)OrderTicket(),
                                          OrderSymbol(),
                                          broker,
                                          false,
                                          (type == OP_BUY),
                                          OrderLots(),
                                          OrderOpenPrice(),
                                          OrderClosePrice(),
                                          OrderStopLoss(),
                                          OrderTakeProfit(),
                                          netPnl,
                                          OrderOpenTime(),
                                          0,
                                          (long)OrderMagicNumber(),
                                          OrderComment());
         if(exportedCount > 0)
            writeOk = writeOk && WriteUtf8Chunk(handle, ",\n");
         writeOk = writeOk && WriteUtf8Chunk(handle, item);
         exportedCount++;
         openCount++;
      }
   }

   if(exportedCount > 0)
      writeOk = writeOk && WriteUtf8Chunk(handle, "\n  ]\n}\n");
   else
      writeOk = writeOk && WriteUtf8Chunk(handle, "  ]\n}\n");

   FileClose(handle);

   if(!writeOk)
   {
      FileDelete(tmpPath, FILE_COMMON);
      UpdateStatusLabel("JSON 写入异常，请重试", clrOrangeRed);
      return false;
   }

   // 原子替换目标快照文件，避免客户端读到半截 JSON
   if(!FileMove(tmpPath, FILE_COMMON, targetPath, FILE_COMMON | FILE_REWRITE))
   {
      int moveErr = GetLastError();
      Print("Tredfolio 原子替换快照失败，尝试下一次重试 err=", moveErr);
      UpdateStatusLabel("文件被占用，5秒后自动重试", clrGold);
      return false;
   }

   g_lastSyncLocalTime = nowLocal;
   MqlDateTime dt;
   TimeToStruct(nowLocal, dt);
   string hhmmss = StringFormat("%02d:%02d:%02d", dt.hour, dt.min, dt.sec);
   string statusMsg = "Tredfolio 只读桥接 | 已同步 " + IntegerToString(exportedCount) +
                      " 笔 (平仓" + IntegerToString(closedCount) + "/持仓" + IntegerToString(openCount) +
                      ") " + hhmmss;
   UpdateStatusLabel(statusMsg, clrMediumSeaGreen);

   if(isManualTrigger)
   {
      Print("Tredfolio 手动同步完成: 共 ", exportedCount, " 笔 (平仓 ", closedCount,
            ", 持仓 ", openCount, ") -> Common\\Files\\", targetPath);
   }
   return true;
}

//+------------------------------------------------------------------+
//| 辅助函数：忽略大小写判断字符串数组中是否已存在某品种                |
//+------------------------------------------------------------------+
bool ArrayContainsStringNoCase(const string &arr[], const string value)
{
   int n = ArraySize(arr);
   for(int i = 0; i < n; i++)
   {
      if(StringCompare(arr[i], value, false) == 0)
         return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| 辅助函数：按上限去重追加待导出报价品种                              |
//+------------------------------------------------------------------+
void AddQuoteSymbolIfUnique(string &symbols[], const string sym, const int maxCount)
{
   if(StringLen(sym) == 0 || ArraySize(symbols) >= maxCount)
      return;
   if(ArrayContainsStringNoCase(symbols, sym))
      return;

   int n = ArraySize(symbols);
   if(ArrayResize(symbols, n + 1, maxCount) >= n + 1)
      symbols[n] = sym;
}

//+------------------------------------------------------------------+
//| 收集待导出实时报价品种：当前图表 + 持仓品种 + MarketWatch 前 40 个 |
//+------------------------------------------------------------------+
void CollectQuoteSymbols(string &symbols[], const int maxCount)
{
   ArrayResize(symbols, 0, maxCount);

   // 1. 当前图表品种优先
   AddQuoteSymbolIfUnique(symbols, Symbol(), maxCount);

   // 2. 当前持仓品种优先保障
   int openTotal = OrdersTotal();
   for(int i = 0; i < openTotal && ArraySize(symbols) < maxCount; i++)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_TRADES))
         continue;
      int type = OrderType();
      if(type != OP_BUY && type != OP_SELL)
         continue;
      AddQuoteSymbolIfUnique(symbols, OrderSymbol(), maxCount);
   }

   // 2.5 最近 7 天有历史平仓单的品种优先保障（防止挂在欧美图表时黄金/其他实盘品种被 MarketWatch 挤出 K 线池）
   datetime recentCutoff = TimeCurrent() - (datetime)(7 * 86400);
   int histTotal = OrdersHistoryTotal();
   for(int i = histTotal - 1; i >= 0 && ArraySize(symbols) < maxCount; i--)
   {
      if(!OrderSelect(i, SELECT_BY_POS, MODE_HISTORY))
         continue;
      int type = OrderType();
      if(type != OP_BUY && type != OP_SELL)
         continue;
      if(OrderCloseTime() < recentCutoff)
         continue;
      AddQuoteSymbolIfUnique(symbols, OrderSymbol(), maxCount);
   }

   // 3. MarketWatch 市场报价列表中的活跃品种 (最多补齐至 maxCount 个)
   int mwTotal = SymbolsTotal(true);
   for(int i = 0; i < mwTotal && ArraySize(symbols) < maxCount; i++)
   {
      string sym = SymbolName(i, true);
      AddQuoteSymbolIfUnique(symbols, sym, maxCount);
   }
}

//+------------------------------------------------------------------+
//| 原子导出轻量级实时盘面报价 (TradingNotes.QuoteFeed.v1)             |
//| 含当前 M1 高低点，防止瞬间插针漏判虚空做单止盈/止损                 |
//+------------------------------------------------------------------+
bool ExportQuotesToJson()
{
   EnsureCommonFolders();

   string symbols[];
   CollectQuoteSymbols(symbols, MAX_QUOTE_SYMBOLS);
   int symCount = ArraySize(symbols);
   if(symCount <= 0)
      return false;

   string targetPath = GetQuotesJsonPath();
   string tmpPath    = GetQuotesTempJsonPath();
   int handle = FileOpen(tmpPath, FILE_WRITE | FILE_BIN | FILE_COMMON);
   if(handle == INVALID_HANDLE)
      return false;

   string broker   = GetBrokerName();
   string nowIso   = FormatDateTimeIso(TimeLocal());

   string header = "{\n";
   header += "  \"protocol\": \"" + QUOTE_PROTOCOL + "\",\n";
   header += "  \"platform\": \"" + BRIDGE_PLATFORM + "\",\n";
   header += "  \"broker\": \"" + JsonEscape(broker) + "\",\n";
   header += "  \"exportedAt\": \"" + nowIso + "\",\n";
   header += "  \"quotes\": [\n";

   bool writeOk = WriteUtf8Chunk(handle, header);
   int exportedQuotes = 0;

   for(int i = 0; i < symCount && writeOk; i++)
   {
      string sym = symbols[i];
      double bid = SymbolInfoDouble(sym, SYMBOL_BID);
      double ask = SymbolInfoDouble(sym, SYMBOL_ASK);
      if(bid <= 0.0) bid = MarketInfo(sym, MODE_BID);
      if(ask <= 0.0) ask = MarketInfo(sym, MODE_ASK);

      if(bid <= 0.0 || ask <= 0.0 || !MathIsValidNumber(bid) || !MathIsValidNumber(ask))
         continue;

      int digits = GetSymbolDigits(sym);
      double m1High = iHigh(sym, PERIOD_M1, 0);
      double m1Low  = iLow(sym, PERIOD_M1, 0);
      double highVal = (m1High > 0.0 && MathIsValidNumber(m1High)) ? MathMax(m1High, bid) : MathMax(bid, ask);
      double lowVal  = (m1Low  > 0.0 && MathIsValidNumber(m1Low))  ? MathMin(m1Low, bid)  : MathMin(bid, ask);

      int spreadPts = (int)SymbolInfoInteger(sym, SYMBOL_SPREAD);
      if(spreadPts <= 0)
      {
         double pt = GetSymbolPoint(sym);
         if(pt > 0.0 && ask >= bid)
            spreadPts = (int)MathRound((ask - bid) / pt);
         else
            spreadPts = 0;
      }

      string item = "    {\n";
      item += "      \"symbol\": \"" + JsonEscape(sym) + "\",\n";
      item += "      \"broker\": \"" + JsonEscape(broker) + "\",\n";
      item += "      \"platform\": \"" + BRIDGE_PLATFORM + "\",\n";
      item += "      \"bid\": " + SafeDoubleStr(bid, digits) + ",\n";
      item += "      \"ask\": " + SafeDoubleStr(ask, digits) + ",\n";
      item += "      \"high\": " + SafeDoubleStr(highVal, digits) + ",\n";
      item += "      \"low\": " + SafeDoubleStr(lowVal, digits) + ",\n";
      item += "      \"spreadPoints\": " + IntegerToString(spreadPts) + ",\n";
      item += "      \"updatedAt\": \"" + nowIso + "\"\n";
      item += "    }";

      if(exportedQuotes > 0)
         writeOk = writeOk && WriteUtf8Chunk(handle, ",\n");
      writeOk = writeOk && WriteUtf8Chunk(handle, item);
      exportedQuotes++;
   }

   if(exportedQuotes > 0)
      writeOk = writeOk && WriteUtf8Chunk(handle, "\n  ]\n}\n");
   else
      writeOk = writeOk && WriteUtf8Chunk(handle, "  ]\n}\n");

   FileClose(handle);

   if(!writeOk || exportedQuotes == 0)
   {
      FileDelete(tmpPath, FILE_COMMON);
      return false;
   }

   if(!FileMove(tmpPath, FILE_COMMON, targetPath, FILE_COMMON | FILE_REWRITE))
      return false;

   return true;
}

//+------------------------------------------------------------------+
//| 原子导出多周期标准 K 线数据 (TradingNotes.CandleFeed.v1)           |
//| 纯只读 iOpen/iHigh/iLow/iClose，供免截图历史匹配与一键抓图使用      |
//+------------------------------------------------------------------+
bool ExportBarsToJson()
{
   EnsureCommonFolders();

   string symbols[];
   CollectQuoteSymbols(symbols, MAX_BAR_SYMBOLS);
   int symCount = ArraySize(symbols);
   if(symCount <= 0)
      return false;

   int wantBars = InpBarsCount;
   if(wantBars < 72) wantBars = 72;
   if(wantBars > 50000) wantBars = 50000;

   string targetPath = GetBarsJsonPath();
   string tmpPath    = GetBarsTempJsonPath();
   int handle = FileOpen(tmpPath, FILE_WRITE | FILE_BIN | FILE_COMMON);
   if(handle == INVALID_HANDLE)
      return false;

   string broker = GetBrokerName();
   string nowIso = FormatDateTimeIso(TimeLocal());

   string header = "{\n";
   header += "  \"protocol\": \"" + BARS_PROTOCOL + "\",\n";
   header += "  \"platform\": \"" + BRIDGE_PLATFORM + "\",\n";
   header += "  \"broker\": \"" + JsonEscape(broker) + "\",\n";
   header += "  \"exportedAt\": \"" + nowIso + "\",\n";
   header += "  \"series\": [\n";

   bool writeOk = WriteUtf8Chunk(handle, header);
   int exportedSeries = 0;

   int tfCodes[6] = { PERIOD_M5, PERIOD_M15, PERIOD_M30, PERIOD_H1, PERIOD_H4, PERIOD_D1 };
   string tfNames[6] = { "M5", "M15", "M30", "H1", "H4", "D1" };

   for(int s = 0; s < symCount && writeOk; s++)
   {
      string sym = symbols[s];
      int digits = GetSymbolDigits(sym);

      for(int t = 0; t < 6 && writeOk; t++)
      {
         int tf = tfCodes[t];
         int avail = iBars(sym, tf);
         if(avail < 20) continue;

         int count = MathMin(avail, wantBars);
         int validCheck = 0;
         for(int c = count - 1; c >= 0; c--)
         {
            datetime ct = iTime(sym, tf, c);
            double co = iOpen(sym, tf, c);
            double ch = iHigh(sym, tf, c);
            double cl = iLow(sym, tf, c);
            double cc = iClose(sym, tf, c);
            if(ct <= 0 || co <= 0.0 || ch <= 0.0 || cl <= 0.0 || cc <= 0.0) continue;
            if(!MathIsValidNumber(co) || !MathIsValidNumber(ch) || !MathIsValidNumber(cl) || !MathIsValidNumber(cc)) continue;
            validCheck++;
            if(validCheck >= 20) break;
         }
         if(validCheck < 20) continue;

         string prefix = "";
         if(exportedSeries > 0) prefix += ",\n";
         prefix += "    {\"symbol\":\"" + JsonEscape(sym) + "\",\"timeframe\":\"" + tfNames[t] + "\",\"digits\":" + IntegerToString(digits) + ",\"bars\":[";
         writeOk = writeOk && WriteUtf8Chunk(handle, prefix);

         string chunk = "";
         int inChunk = 0;
         int writtenBars = 0;

         for(int k = count - 1; k >= 0 && writeOk; k--)
         {
            datetime bt = iTime(sym, tf, k);
            double bo = iOpen(sym, tf, k);
            double bh = iHigh(sym, tf, k);
            double bl = iLow(sym, tf, k);
            double bc = iClose(sym, tf, k);
            if(bt <= 0 || bo <= 0.0 || bh <= 0.0 || bl <= 0.0 || bc <= 0.0) continue;
            if(!MathIsValidNumber(bo) || !MathIsValidNumber(bh) || !MathIsValidNumber(bl) || !MathIsValidNumber(bc)) continue;

            if(writtenBars > 0) chunk += ",";
            chunk += "[" + IntegerToString((long)bt) + ","
                   + SafeDoubleStr(bo, digits) + ","
                   + SafeDoubleStr(bh, digits) + ","
                   + SafeDoubleStr(bl, digits) + ","
                   + SafeDoubleStr(bc, digits) + "]";
            writtenBars++;
            inChunk++;

            if(inChunk >= 200)
            {
               writeOk = writeOk && WriteUtf8Chunk(handle, chunk);
               chunk = "";
               inChunk = 0;
            }
         }

         if(StringLen(chunk) > 0)
            writeOk = writeOk && WriteUtf8Chunk(handle, chunk);

         writeOk = writeOk && WriteUtf8Chunk(handle, "]}");
         exportedSeries++;
      }
   }

   writeOk = writeOk && WriteUtf8Chunk(handle, "\n  ]\n}\n");
   FileClose(handle);

   if(!writeOk || exportedSeries == 0)
   {
      FileDelete(tmpPath, FILE_COMMON);
      return false;
   }

   if(!FileMove(tmpPath, FILE_COMMON, targetPath, FILE_COMMON | FILE_REWRITE))
      return false;

   return true;
}

//+------------------------------------------------------------------+
//| 导出当前图表模板 (.tpl) 方便导入自定义指标                         |
//+------------------------------------------------------------------+
void ExportChartTemplate()
{
   FolderCreate(BRIDGE_ROOT_DIR, 0);
   EnsureCommonFolders();

   bool saved = ChartSaveTemplate(0, TPL_CHART_REL_PATH);
   if(!saved)
   {
      int err = GetLastError();
      UpdateStatusLabel("模板保存失败 (错误码 " + IntegerToString(err) + ")", clrOrangeRed);
      Print("Tredfolio 保存图表模板失败 err=", err);
      return;
   }

   // 同时镜像一份到 FILE_COMMON，方便 Tredfolio 客户端直接扫描读取
   bool mirrored = CopyLocalFileToCommon(TPL_LOCAL_FILE_PATH, TPL_COMMON_PATH);
   MqlDateTime dt;
   TimeToStruct(TimeLocal(), dt);
   string hhmmss = StringFormat("%02d:%02d:%02d", dt.hour, dt.min, dt.sec);

   if(mirrored)
      UpdateStatusLabel("模板已导出: TradingNotes\\chart_template.tpl (" + hhmmss + ")", clrDeepSkyBlue);
   else
      UpdateStatusLabel("模板已保存到 MQL4\\Files\\TradingNotes (" + hhmmss + ")", clrDeepSkyBlue);

   Print("Tredfolio 图表模板已保存: MQL4\\Files\\TradingNotes\\chart_template.tpl",
         mirrored ? " (已同步镜像到 Common\\Files\\TradingNotes\\chart_template.tpl)" : "");
}

//+------------------------------------------------------------------+
//| 纯 MQL 二进制复制：将本地 Files 文件镜像到 FILE_COMMON             |
//+------------------------------------------------------------------+
bool CopyLocalFileToCommon(const string localPath, const string commonPath)
{
   int src = FileOpen(localPath, FILE_READ | FILE_BIN);
   if(src == INVALID_HANDLE)
      return false;

   ulong size = FileSize(src);
   if(size == 0)
   {
      FileClose(src);
      return false;
   }

   uchar buffer[];
   if(ArrayResize(buffer, (int)size) < (int)size)
   {
      FileClose(src);
      return false;
   }

   uint readBytes = FileReadArray(src, buffer, 0, (int)size);
   FileClose(src);
   if(readBytes == 0)
      return false;

   int dst = FileOpen(commonPath, FILE_WRITE | FILE_BIN | FILE_COMMON);
   if(dst == INVALID_HANDLE)
      return false;

   uint written = FileWriteArray(dst, buffer, 0, (int)readBytes);
   FileClose(dst);
   return (written == readBytes);
}

//+------------------------------------------------------------------+
//| 创建图表角落克制小按钮与状态提示                                   |
//+------------------------------------------------------------------+
void CreatePanelObjects()
{
   DeletePanelObjects();

   int btnW1   = 118;
   int btnW2   = 106;
   int btnH    = 22;
   int gap     = 6;
   int marginX = 12;
   int marginY = 10;

   bool isRight = (InpPanelCorner == CORNER_RIGHT_UPPER || InpPanelCorner == CORNER_RIGHT_LOWER);
   bool isLower = (InpPanelCorner == CORNER_LEFT_LOWER  || InpPanelCorner == CORNER_RIGHT_LOWER);

   int xBtn1 = isRight ? (marginX + btnW2 + gap + btnW1) : marginX;
   int xBtn2 = isRight ? (marginX + btnW2) : (marginX + btnW1 + gap);
   int yBtns = isLower ? (marginY + 18 + btnH) : (marginY + 18);

   int xLbl  = marginX;
   int yLbl  = isLower ? marginY : (yBtns + btnH + 4);
   ENUM_ANCHOR_POINT lblAnchor = ANCHOR_LEFT_UPPER;
   if(InpPanelCorner == CORNER_LEFT_LOWER)       lblAnchor = ANCHOR_LEFT_LOWER;
   else if(InpPanelCorner == CORNER_RIGHT_UPPER) lblAnchor = ANCHOR_RIGHT_UPPER;
   else if(InpPanelCorner == CORNER_RIGHT_LOWER) lblAnchor = ANCHOR_RIGHT_LOWER;

   CreateButton(BTN_SYNC, "同步订单到笔记", xBtn1, yBtns, btnW1, btnH, C'30,41,59', C'71,85,105', clrWhite);
   CreateButton(BTN_TPL,  "保存模板(.tpl)", xBtn2, yBtns, btnW2, btnH, C'30,41,59', C'71,85,105', C'203,213,225');

   if(ObjectCreate(0, LBL_STATUS, OBJ_LABEL, 0, 0, 0))
   {
      ObjectSetInteger(0, LBL_STATUS, OBJPROP_CORNER, InpPanelCorner);
      ObjectSetInteger(0, LBL_STATUS, OBJPROP_ANCHOR, lblAnchor);
      ObjectSetInteger(0, LBL_STATUS, OBJPROP_XDISTANCE, xLbl);
      ObjectSetInteger(0, LBL_STATUS, OBJPROP_YDISTANCE, yLbl);
      ObjectSetInteger(0, LBL_STATUS, OBJPROP_FONTSIZE, 8);
      ObjectSetString(0,  LBL_STATUS, OBJPROP_FONT, "Microsoft YaHei");
      ObjectSetInteger(0, LBL_STATUS, OBJPROP_COLOR, clrSilver);
      ObjectSetString(0,  LBL_STATUS, OBJPROP_TEXT, "Tredfolio 只读桥接 | 初始化中...");
      ObjectSetInteger(0, LBL_STATUS, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, LBL_STATUS, OBJPROP_HIDDEN, true);
   }
   ChartRedraw(0);
}

//+------------------------------------------------------------------+
//| 创建单个克制风格按钮                                               |
//+------------------------------------------------------------------+
void CreateButton(const string name,
                  const string text,
                  const int x,
                  const int y,
                  const int w,
                  const int h,
                  const color bgColor,
                  const color borderColor,
                  const color textColor)
{
   if(!ObjectCreate(0, name, OBJ_BUTTON, 0, 0, 0))
      return;

   ObjectSetInteger(0, name, OBJPROP_CORNER, InpPanelCorner);
   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetInteger(0, name, OBJPROP_XSIZE, w);
   ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
   ObjectSetInteger(0, name, OBJPROP_BGCOLOR, bgColor);
   ObjectSetInteger(0, name, OBJPROP_BORDER_COLOR, borderColor);
   ObjectSetInteger(0, name, OBJPROP_COLOR, textColor);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, 8);
   ObjectSetString(0,  name, OBJPROP_FONT, "Microsoft YaHei");
   ObjectSetString(0,  name, OBJPROP_TEXT, text);
   ObjectSetInteger(0, name, OBJPROP_STATE, false);
   ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
   ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
}

//+------------------------------------------------------------------+
//| 更新状态栏文本                                                     |
//+------------------------------------------------------------------+
void UpdateStatusLabel(const string text, const color clr)
{
   if(ObjectFind(0, LBL_STATUS) < 0)
      return;
   ObjectSetString(0, LBL_STATUS, OBJPROP_TEXT, text);
   ObjectSetInteger(0, LBL_STATUS, OBJPROP_COLOR, clr);
}

//+------------------------------------------------------------------+
//| 卸载时清理本插件创建的图表对象                                     |
//+------------------------------------------------------------------+
void DeletePanelObjects()
{
   ObjectDelete(0, BTN_SYNC);
   ObjectDelete(0, BTN_TPL);
   ObjectDelete(0, LBL_STATUS);
}
//+------------------------------------------------------------------+
