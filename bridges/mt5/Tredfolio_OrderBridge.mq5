//+------------------------------------------------------------------+
//|                                     Tredfolio_OrderBridge.mq5 |
//|                                   Tredfolio Official ReadOnly |
//|     100% 只读订单同步桥接插件 (零 DLL / 零网络 / 零下单权限)       |
//+------------------------------------------------------------------+
#property copyright "Tredfolio"
#property link      "https://tredfolio.com"
#property version   "1.34"
#property description "Tredfolio 官方只读订单、实时报价与标准 K 线桥接插件 (MT5 版)"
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
#define BRIDGE_PLATFORM     "MT5"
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

//--- 做单时刻点差缓存结构 (以 MT5 Position ID 为唯一键)
struct SpreadCacheItem
{
   long     positionId;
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

   if(CaptureOpenPositionSpreads())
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
   Print("Tredfolio 只读桥接插件 (MT5 v1.33) 已启动。账户: ", AccountInfoInteger(ACCOUNT_LOGIN),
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
//| 轻量巡检当前持仓，首次发现新开仓时立即锁存做单时刻点差               |
//+------------------------------------------------------------------+
void OnTick()
{
   if(CaptureOpenPositionSpreads())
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
//| TradeTransaction function                                        |
//| 任何品种成交或持仓变化瞬间立刻捕获点差并触发静默同步                 |
//+------------------------------------------------------------------+
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
{
   if(trans.type == TRADE_TRANSACTION_DEAL_ADD ||
      trans.type == TRADE_TRANSACTION_POSITION)
   {
      if(CaptureOpenPositionSpreads())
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
//| 每 N 秒保底检测开仓/平仓/止损止盈变动，并推送实时盘面报价           |
//+------------------------------------------------------------------+
void OnTimer()
{
   bool foundNewSpread = CaptureOpenPositionSpreads();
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
      if(CaptureOpenPositionSpreads())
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
   return BRIDGE_ORDERS_DIR + "\\orders_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + ".json";
}

//+------------------------------------------------------------------+
//| 获取临时暂存 JSON 路径 (置于 cache 目录，避免干扰 orders 目录监听)  |
//+------------------------------------------------------------------+
string GetOrdersTempJsonPath()
{
   return BRIDGE_CACHE_DIR + "\\orders_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + ".json.tmp";
}

//+------------------------------------------------------------------+
//| 获取实时报价快照输出路径 (相对 FILE_COMMON)                        |
//+------------------------------------------------------------------+
string GetQuotesJsonPath()
{
   return BRIDGE_QUOTES_DIR + "\\quotes_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + ".json";
}

//+------------------------------------------------------------------+
//| 获取实时报价临时暂存路径 (置于 cache 目录，原子移动防半截读取)      |
//+------------------------------------------------------------------+
string GetQuotesTempJsonPath()
{
   return BRIDGE_CACHE_DIR + "\\quotes_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + ".json.tmp";
}

string GetBarsJsonPath()
{
   return BRIDGE_BARS_DIR + "\\bars_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + ".json";
}

string GetBarsTempJsonPath()
{
   return BRIDGE_CACHE_DIR + "\\bars_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + ".json.tmp";
}

//+------------------------------------------------------------------+
//| 获取点差缓存文件路径 (置于 cache 目录，避免被当作订单文件扫描)       |
//+------------------------------------------------------------------+
string GetSpreadCachePath()
{
   return BRIDGE_CACHE_DIR + "\\spread_cache_" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + ".dat";
}

//+------------------------------------------------------------------+
//| 获取券商/服务器名称                                                |
//+------------------------------------------------------------------+
string GetBrokerName()
{
   string srv = AccountInfoString(ACCOUNT_SERVER);
   if(StringLen(srv) > 0)
      return srv;
   string comp = AccountInfoString(ACCOUNT_COMPANY);
   if(StringLen(comp) > 0)
      return comp;
   return "UnknownBroker";
}

//+------------------------------------------------------------------+
//| 获取品种小数位数                                                   |
//+------------------------------------------------------------------+
int GetSymbolDigits(const string sym)
{
   long d = 0;
   if(SymbolInfoInteger(sym, SYMBOL_DIGITS, d) && d >= 0)
      return (int)d;
   return 5;
}

//+------------------------------------------------------------------+
//| 获取品种最小报价单位 (Point)                                       |
//+------------------------------------------------------------------+
double GetSymbolPoint(const string sym)
{
   double pt = 0.0;
   if(SymbolInfoDouble(sym, SYMBOL_POINT, pt) && pt > 0.0 && MathIsValidNumber(pt))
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

   long sp = 0;
   if(SymbolInfoInteger(sym, SYMBOL_SPREAD, sp) && sp > 0)
      return (int)sp;

   if(bid > 0.0 && ask > 0.0)
      return (int)sp; // 允许零点差 ECN 账户返回 0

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
int FindCachedSpread(const long posId)
{
   int total = ArraySize(g_spreadCache);
   for(int i = 0; i < total; i++)
   {
      if(g_spreadCache[i].positionId == posId)
         return g_spreadCache[i].spreadPoints;
   }
   return -1;
}

//+------------------------------------------------------------------+
//| 记录新持仓开仓时刻的点差                                           |
//+------------------------------------------------------------------+
bool RecordSpreadIfMissing(const long posId, const string sym)
{
   if(posId <= 0)
      return false;
   if(FindCachedSpread(posId) >= 0)
      return false;

   int sp = GetCurrentSpreadPoints(sym);
   if(sp < 0)
      return false;

   int n = ArraySize(g_spreadCache);
   if(ArrayResize(g_spreadCache, n + 1, 64) < n + 1)
      return false;

   g_spreadCache[n].positionId   = posId;
   g_spreadCache[n].spreadPoints = sp;
   g_spreadCache[n].capturedAt   = TimeCurrent();
   return true;
}

//+------------------------------------------------------------------+
//| 扫描当前所有持仓，首次发现持仓时立即捕获做单时刻点差                 |
//+------------------------------------------------------------------+
bool CaptureOpenPositionSpreads()
{
   bool added = false;
   int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long type = PositionGetInteger(POSITION_TYPE);
      if(type != POSITION_TYPE_BUY && type != POSITION_TYPE_SELL)
         continue;

      long posId = PositionGetInteger(POSITION_IDENTIFIER);
      string sym = PositionGetString(POSITION_SYMBOL);
      if(RecordSpreadIfMissing(posId, sym))
         added = true;
   }
   return added;
}

//+------------------------------------------------------------------+
//| 清理过旧的点差缓存记录                                             |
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
      long posId  = StringToInteger(parts[0]);
      int sp      = (int)StringToInteger(parts[1]);
      datetime ts = (cnt >= 3) ? (datetime)StringToInteger(parts[2]) : TimeCurrent();
      if(posId <= 0 || sp < 0)
         continue;
      if(FindCachedSpread(posId) >= 0)
         continue;
      int n = ArraySize(g_spreadCache);
      if(ArrayResize(g_spreadCache, n + 1, 64) >= n + 1)
      {
         g_spreadCache[n].positionId   = posId;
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
      string line = IntegerToString(g_spreadCache[i].positionId) + "," +
                    IntegerToString(g_spreadCache[i].spreadPoints) + "," +
                    IntegerToString((long)g_spreadCache[i].capturedAt);
      FileWriteString(h, line + "\n");
   }
   FileClose(h);
}

//+------------------------------------------------------------------+
//| 辅助函数：判断 long 数组中是否已包含指定值                          |
//+------------------------------------------------------------------+
bool ArrayContainsLong(const long &arr[], const long value)
{
   int n = ArraySize(arr);
   for(int i = 0; i < n; i++)
   {
      if(arr[i] == value)
         return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| 生成轻量订单状态指纹，用于 5 秒静默变更检测                         |
//+------------------------------------------------------------------+
string BuildStateSignature()
{
   int openCount = 0;
   long openIdSum = 0;
   double openRiskSum = 0.0;

   int totalPos = PositionsTotal();
   for(int i = 0; i < totalPos; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long type = PositionGetInteger(POSITION_TYPE);
      if(type != POSITION_TYPE_BUY && type != POSITION_TYPE_SELL)
         continue;
      openCount++;
      openIdSum   += PositionGetInteger(POSITION_IDENTIFIER);
      openRiskSum += PositionGetDouble(POSITION_SL) +
                     PositionGetDouble(POSITION_TP) +
                     PositionGetDouble(POSITION_VOLUME);
   }

   datetime fromTime = TimeCurrent() - (datetime)(g_historyDays * 86400);
   int dealCount = 0;
   ulong lastDealTicket = 0;
   datetime lastDealTime = 0;

   if(HistorySelect(fromTime, TimeCurrent() + 86400))
   {
      dealCount = HistoryDealsTotal();
      if(dealCount > 0)
      {
         lastDealTicket = HistoryDealGetTicket(dealCount - 1);
         if(lastDealTicket > 0)
            lastDealTime = (datetime)HistoryDealGetInteger(lastDealTicket, DEAL_TIME);
      }
   }

   return IntegerToString(openCount) + "|" +
          IntegerToString(openIdSum) + "|" +
          DoubleToString(openRiskSum, 5) + "|" +
          IntegerToString(dealCount) + "|" +
          IntegerToString((long)lastDealTicket) + "|" +
          IntegerToString((long)lastDealTime);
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
//| 手数格式化                                                         |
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
      default:         return "M15";
   }
}

string BuildOrderJsonItem(const string ticketIdStr,
                          const long spreadLookupPosId,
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

   // 优先使用做单时刻缓存的真实点差
   int spreadVal = FindCachedSpread(spreadLookupPosId);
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
   json += "      \"ticketId\": \"" + JsonEscape(ticketIdStr) + "\",\n";
   json += "      \"symbol\": \"" + JsonEscape(sym) + "\",\n";
   json += "      \"broker\": \"" + JsonEscape(broker) + "\",\n";
   json += "      \"account\": \"" + IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)) + "\",\n";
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
//| 根据 Position ID 重建 MT5 已平仓交易并输出 JSON 字符串              |
//+------------------------------------------------------------------+
bool BuildClosedPositionJson(const long posId,
                             const bool isStillOpen,
                             const string broker,
                             string &outJson)
{
   if(!HistorySelectByPosition(posId))
      return false;

   int dealsTotal = HistoryDealsTotal();
   if(dealsTotal <= 0)
      return false;

   string   sym             = "";
   bool     directionSet    = false;
   bool     isBuy           = true;
   double   inVol           = 0.0;
   double   inPriceWeighted = 0.0;
   double   outVol          = 0.0;
   double   outPriceWeighted= 0.0;
   datetime entryTime       = 0;
   datetime exitTime        = 0;
   double   inCommFee       = 0.0;
   double   outNetPnl       = 0.0;
   double   sl              = 0.0;
   double   tp              = 0.0;
   double   inSl            = 0.0;
   double   inTp            = 0.0;
   long     magic           = 0;
   string   inComment       = "";
   string   outComment      = "";
   ulong    lastOutDeal     = 0;

   for(int i = 0; i < dealsTotal; i++)
   {
      ulong dealTicket = HistoryDealGetTicket(i);
      if(dealTicket == 0)
         continue;

      long dealType  = HistoryDealGetInteger(dealTicket, DEAL_TYPE);
      if(dealType != DEAL_TYPE_BUY && dealType != DEAL_TYPE_SELL)
         continue;

      long     dealEntry = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
      double   vol       = HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
      double   price     = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
      datetime dTime     = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
      double   profit    = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
      double   swap      = HistoryDealGetDouble(dealTicket, DEAL_SWAP);
      double   comm      = HistoryDealGetDouble(dealTicket, DEAL_COMMISSION);
      double   fee       = HistoryDealGetDouble(dealTicket, DEAL_FEE);
      double   dSl       = HistoryDealGetDouble(dealTicket, DEAL_SL);
      double   dTp       = HistoryDealGetDouble(dealTicket, DEAL_TP);
      long     dMagic    = HistoryDealGetInteger(dealTicket, DEAL_MAGIC);
      string   dComment  = HistoryDealGetString(dealTicket, DEAL_COMMENT);
      string   dSym      = HistoryDealGetString(dealTicket, DEAL_SYMBOL);

      if(StringLen(sym) == 0 && StringLen(dSym) > 0)
         sym = dSym;
      if(magic == 0 && dMagic != 0)
         magic = dMagic;

      if(dealEntry == DEAL_ENTRY_IN)
      {
         if(!directionSet)
         {
            isBuy = (dealType == DEAL_TYPE_BUY);
            directionSet = true;
         }
         inVol           += vol;
         inPriceWeighted += price * vol;
         if(entryTime == 0 || dTime < entryTime)
            entryTime = dTime;
         inCommFee += comm + fee + swap;
         if(dSl > 0.0) inSl = dSl;
         if(dTp > 0.0) inTp = dTp;
         if(StringLen(inComment) == 0 && StringLen(dComment) > 0)
            inComment = dComment;
      }
      else if(dealEntry == DEAL_ENTRY_OUT ||
              dealEntry == DEAL_ENTRY_INOUT ||
              dealEntry == DEAL_ENTRY_OUT_BY)
      {
         if(!directionSet)
         {
            // 若缺少 IN 成交，平仓方向与原持仓方向相反
            isBuy = (dealType == DEAL_TYPE_SELL);
            directionSet = true;
         }
         double closeVol = (dealEntry == DEAL_ENTRY_INOUT && inVol > 0.0) ? MathMin(vol, inVol) : vol;
         outVol           += closeVol;
         outPriceWeighted += price * closeVol;
         if(dTime > exitTime)
            exitTime = dTime;
         outNetPnl += profit + swap + comm + fee;
         if(dSl > 0.0) sl = dSl;
         if(dTp > 0.0) tp = dTp;
         if(StringLen(dComment) > 0)
            outComment = dComment;
         lastOutDeal = dealTicket;
      }
   }

   if(outVol <= 0.0 || StringLen(sym) == 0)
      return false;

   if(sl <= 0.0) sl = inSl;
   if(tp <= 0.0) tp = inTp;

   // 若成交记录未带止损止盈，回退从该持仓历史委托单中读取
   if(sl <= 0.0 || tp <= 0.0)
   {
      int ordTotal = HistoryOrdersTotal();
      for(int i = ordTotal - 1; i >= 0; i--)
      {
         ulong ordTicket = HistoryOrderGetTicket(i);
         if(ordTicket == 0)
            continue;
         double oSl = HistoryOrderGetDouble(ordTicket, ORDER_SL);
         double oTp = HistoryOrderGetDouble(ordTicket, ORDER_TP);
         if(sl <= 0.0 && oSl > 0.0) sl = oSl;
         if(tp <= 0.0 && oTp > 0.0) tp = oTp;
         if(sl > 0.0 && tp > 0.0)
            break;
      }
   }

   double entryPrice = (inVol > 0.0) ? (inPriceWeighted / inVol) : 0.0;
   double exitPrice  = outPriceWeighted / outVol;

   // 若该持仓已完全平仓，合并开仓端手续费/费率；若仅部分平仓，按平仓比例分摊开仓端手续费
   double allocInComm = inCommFee;
   if(isStillOpen && inVol > 0.0)
      allocInComm = inCommFee * MathMin(1.0, outVol / inVol);
   double totalNetPnl = outNetPnl + allocInComm;

   string comment = (StringLen(inComment) > 0) ? inComment : outComment;
   string ticketIdStr = isStillOpen
                        ? (IntegerToString(posId) + "_part_" + IntegerToString((long)lastOutDeal))
                        : IntegerToString(posId);

   outJson = BuildOrderJsonItem(ticketIdStr,
                                posId,
                                sym,
                                broker,
                                true,
                                isBuy,
                                outVol,
                                entryPrice,
                                exitPrice,
                                sl,
                                tp,
                                totalNetPnl,
                                entryTime,
                                exitTime,
                                magic,
                                comment);
   return true;
}

//+------------------------------------------------------------------+
//| 查询当前持仓在开仓端产生的手续费 (供浮动净盈亏精确统计)              |
//+------------------------------------------------------------------+
double GetOpenPositionEntryCommFee(const long posId, const double currentOpenVol)
{
   if(!HistorySelectByPosition(posId))
      return 0.0;

   double totalInVol = 0.0;
   double totalInCommFee = 0.0;
   int dealsTotal = HistoryDealsTotal();
   for(int i = 0; i < dealsTotal; i++)
   {
      ulong dealTicket = HistoryDealGetTicket(i);
      if(dealTicket == 0)
         continue;
      if(HistoryDealGetInteger(dealTicket, DEAL_ENTRY) != DEAL_ENTRY_IN)
         continue;
      totalInVol     += HistoryDealGetDouble(dealTicket, DEAL_VOLUME);
      totalInCommFee += HistoryDealGetDouble(dealTicket, DEAL_COMMISSION) +
                        HistoryDealGetDouble(dealTicket, DEAL_FEE);
   }

   if(totalInVol <= 0.0)
      return totalInCommFee;
   return totalInCommFee * MathMin(1.0, currentOpenVol / totalInVol);
}

//+------------------------------------------------------------------+
//| 导出最近 N 天已平仓订单 + 当前持仓订单到统一账户快照 JSON            |
//+------------------------------------------------------------------+
bool SyncOrdersToJson(const bool isManualTrigger)
{
   EnsureCommonFolders();

   // 先收集所有当前仍在持仓中的 Position ID
   long openPosIds[];
   int openPosTotal = PositionsTotal();
   ArrayResize(openPosIds, 0, MathMax(openPosTotal, 16));
   for(int i = 0; i < openPosTotal; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long type = PositionGetInteger(POSITION_TYPE);
      if(type != POSITION_TYPE_BUY && type != POSITION_TYPE_SELL)
         continue;
      long posId = PositionGetInteger(POSITION_IDENTIFIER);
      if(!ArrayContainsLong(openPosIds, posId))
      {
         int n = ArraySize(openPosIds);
         if(ArrayResize(openPosIds, n + 1, 32) >= n + 1)
            openPosIds[n] = posId;
      }
   }

   // 再收集最近 N 天内有平仓成交的所有 Position ID (按平仓时间倒序)
   datetime fromTime = TimeCurrent() - (datetime)(g_historyDays * 86400);
   long closedPosIds[];
   ArrayResize(closedPosIds, 0, 64);

   if(HistorySelect(fromTime, TimeCurrent() + 86400))
   {
      int dealsTotal = HistoryDealsTotal();
      for(int i = dealsTotal - 1; i >= 0; i--)
      {
         ulong dealTicket = HistoryDealGetTicket(i);
         if(dealTicket == 0)
            continue;
         long dealType = HistoryDealGetInteger(dealTicket, DEAL_TYPE);
         if(dealType != DEAL_TYPE_BUY && dealType != DEAL_TYPE_SELL)
            continue;
         long dealEntry = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
         if(dealEntry != DEAL_ENTRY_OUT &&
            dealEntry != DEAL_ENTRY_INOUT &&
            dealEntry != DEAL_ENTRY_OUT_BY)
            continue;
         long posId = HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
         if(posId <= 0)
            continue;
         if(!ArrayContainsLong(closedPosIds, posId))
         {
            int n = ArraySize(closedPosIds);
            if(ArrayResize(closedPosIds, n + 1, 64) >= n + 1)
               closedPosIds[n] = posId;
         }
      }
   }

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

   string broker   = GetBrokerName();
   string account  = IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN));
   datetime nowLocal = TimeLocal();

   string header = "{\n";
   header += "  \"protocol\": \"" + BRIDGE_PROTOCOL + "\",\n";
   header += "  \"platform\": \"" + BRIDGE_PLATFORM + "\",\n";
   header += "  \"chartTimeframe\": \"" + GetChartTimeframeCode() + "\",\n";
   header += "  \"broker\": \"" + JsonEscape(broker) + "\",\n";
   header += "  \"account\": \"" + JsonEscape(account) + "\",\n";
   header += "  \"accountInfo\": {\n";
   header += "    \"isDemo\": " + ((AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_DEMO) ? "true" : "false") + ",\n";
   header += "    \"currency\": \"" + JsonEscape(AccountInfoString(ACCOUNT_CURRENCY)) + "\",\n";
   header += "    \"balance\": " + DoubleToString(AccountInfoDouble(ACCOUNT_BALANCE), 2) + ",\n";
   header += "    \"equity\": " + DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY), 2) + ",\n";
   header += "    \"leverage\": " + IntegerToString(AccountInfoInteger(ACCOUNT_LEVERAGE)) + "\n";
   header += "  },\n";
   header += "  \"exportedAt\": \"" + FormatDateTimeIso(nowLocal) + "\",\n";
   header += "  \"orders\": [\n";

   bool writeOk = WriteUtf8Chunk(handle, header);
   int exportedCount = 0;
   int closedCount   = 0;
   int openCount     = 0;

   // 1. 写入已平仓交易记录
   int closedTotal = ArraySize(closedPosIds);
   for(int i = 0; i < closedTotal && writeOk; i++)
   {
      long posId = closedPosIds[i];
      bool stillOpen = ArrayContainsLong(openPosIds, posId);
      string itemJson = "";
      if(!BuildClosedPositionJson(posId, stillOpen, broker, itemJson))
         continue;

      if(exportedCount > 0)
         writeOk = writeOk && WriteUtf8Chunk(handle, ",\n");
      writeOk = writeOk && WriteUtf8Chunk(handle, itemJson);
      exportedCount++;
      closedCount++;
   }

   // 2. 写入当前持仓订单
   if(InpIncludeOpenOrders && writeOk)
   {
      int posTotal = PositionsTotal();
      for(int i = 0; i < posTotal && writeOk; i++)
      {
         ulong ticket = PositionGetTicket(i);
         if(ticket == 0)
            continue;
         long posType = PositionGetInteger(POSITION_TYPE);
         if(posType != POSITION_TYPE_BUY && posType != POSITION_TYPE_SELL)
            continue;

         long     posId      = PositionGetInteger(POSITION_IDENTIFIER);
         string   sym        = PositionGetString(POSITION_SYMBOL);
         double   lots       = PositionGetDouble(POSITION_VOLUME);
         double   entryPrice = PositionGetDouble(POSITION_PRICE_OPEN);
         double   curPrice   = PositionGetDouble(POSITION_PRICE_CURRENT);
         double   sl         = PositionGetDouble(POSITION_SL);
         double   tp         = PositionGetDouble(POSITION_TP);
         double   profit     = PositionGetDouble(POSITION_PROFIT);
         double   swap       = PositionGetDouble(POSITION_SWAP);
         datetime entryTime  = (datetime)PositionGetInteger(POSITION_TIME);
         long     magic      = PositionGetInteger(POSITION_MAGIC);
         string   comment    = PositionGetString(POSITION_COMMENT);

         double entryCommFee = GetOpenPositionEntryCommFee(posId, lots);
         double netPnl       = profit + swap + entryCommFee;

         string itemJson = BuildOrderJsonItem(IntegerToString(posId),
                                              posId,
                                              sym,
                                              broker,
                                              false,
                                              (posType == POSITION_TYPE_BUY),
                                              lots,
                                              entryPrice,
                                              curPrice,
                                              sl,
                                              tp,
                                              netPnl,
                                              entryTime,
                                              0,
                                              magic,
                                              comment);
         if(exportedCount > 0)
            writeOk = writeOk && WriteUtf8Chunk(handle, ",\n");
         writeOk = writeOk && WriteUtf8Chunk(handle, itemJson);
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

   // 原子替换快照文件，避免桌面端读到未写完的文件
   if(!FileMove(tmpPath, FILE_COMMON, targetPath, FILE_COMMON | FILE_REWRITE))
   {
      int moveErr = GetLastError();
      Print("Tredfolio 原子替换快照失败，下一次自动重试 err=", moveErr);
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
   int posTotal = PositionsTotal();
   for(int i = 0; i < posTotal && ArraySize(symbols) < maxCount; i++)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;
      long posType = PositionGetInteger(POSITION_TYPE);
      if(posType != POSITION_TYPE_BUY && posType != POSITION_TYPE_SELL)
         continue;
      AddQuoteSymbolIfUnique(symbols, PositionGetString(POSITION_SYMBOL), maxCount);
   }

   // 2.5 最近 7 天有历史成交的品种优先保障（防止活跃交易品种被 MarketWatch 挤出 K 线池）
   datetime recentCutoff = TimeCurrent() - (datetime)(7 * 86400);
   if(HistorySelect(recentCutoff, TimeCurrent() + 86400))
   {
      int dealTotal = HistoryDealsTotal();
      for(int i = dealTotal - 1; i >= 0 && ArraySize(symbols) < maxCount; i--)
      {
         ulong dealTicket = HistoryDealGetTicket(i);
         if(dealTicket == 0)
            continue;
         long dType = HistoryDealGetInteger(dealTicket, DEAL_TYPE);
         if(dType != DEAL_TYPE_BUY && dType != DEAL_TYPE_SELL)
            continue;
         string dSym = HistoryDealGetString(dealTicket, DEAL_SYMBOL);
         AddQuoteSymbolIfUnique(symbols, dSym, maxCount);
      }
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
      double bid = 0.0;
      double ask = 0.0;

      MqlTick tick;
      if(SymbolInfoTick(sym, tick))
      {
         bid = tick.bid;
         ask = tick.ask;
      }
      if(bid <= 0.0) bid = SymbolInfoDouble(sym, SYMBOL_BID);
      if(ask <= 0.0) ask = SymbolInfoDouble(sym, SYMBOL_ASK);

      if(bid <= 0.0 || ask <= 0.0 || !MathIsValidNumber(bid) || !MathIsValidNumber(ask))
         continue;

      int digits = GetSymbolDigits(sym);
      double highArr[1];
      double lowArr[1];
      double m1High = (CopyHigh(sym, PERIOD_M1, 0, 1, highArr) == 1) ? highArr[0] : 0.0;
      double m1Low  = (CopyLow(sym, PERIOD_M1, 0, 1, lowArr) == 1)   ? lowArr[0]  : 0.0;
      double highVal = (m1High > 0.0 && MathIsValidNumber(m1High)) ? MathMax(m1High, bid) : MathMax(bid, ask);
      double lowVal  = (m1Low  > 0.0 && MathIsValidNumber(m1Low))  ? MathMin(m1Low, bid)  : MathMin(bid, ask);

      long sp = 0;
      int spreadPts = 0;
      if(SymbolInfoInteger(sym, SYMBOL_SPREAD, sp) && sp > 0)
         spreadPts = (int)sp;
      else
      {
         double pt = GetSymbolPoint(sym);
         if(pt > 0.0 && ask >= bid)
            spreadPts = (int)MathRound((ask - bid) / pt);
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
//| 纯只读 CopyRates，供免截图历史匹配与一键抓图使用                   |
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

   ENUM_TIMEFRAMES tfCodes[6] = { PERIOD_M5, PERIOD_M15, PERIOD_M30, PERIOD_H1, PERIOD_H4, PERIOD_D1 };
   string tfNames[6] = { "M5", "M15", "M30", "H1", "H4", "D1" };

   for(int s = 0; s < symCount && writeOk; s++)
   {
      string sym = symbols[s];
      int digits = GetSymbolDigits(sym);

      for(int t = 0; t < 6 && writeOk; t++)
      {
         MqlRates rates[];
         ArraySetAsSeries(rates, false);
         int copied = CopyRates(sym, tfCodes[t], 0, wantBars, rates);
         if(copied < 20) continue;

         int validCheck = 0;
         for(int c = 0; c < copied; c++)
         {
            if(rates[c].time <= 0 || rates[c].open <= 0.0 || rates[c].high <= 0.0 || rates[c].low <= 0.0 || rates[c].close <= 0.0) continue;
            if(!MathIsValidNumber(rates[c].open) || !MathIsValidNumber(rates[c].high) || !MathIsValidNumber(rates[c].low) || !MathIsValidNumber(rates[c].close)) continue;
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

         for(int k = 0; k < copied && writeOk; k++)
         {
            if(rates[k].time <= 0 || rates[k].open <= 0.0 || rates[k].high <= 0.0 || rates[k].low <= 0.0 || rates[k].close <= 0.0) continue;
            if(!MathIsValidNumber(rates[k].open) || !MathIsValidNumber(rates[k].high) || !MathIsValidNumber(rates[k].low) || !MathIsValidNumber(rates[k].close)) continue;

            if(writtenBars > 0) chunk += ",";
            chunk += "[" + IntegerToString((long)rates[k].time) + ","
                   + SafeDoubleStr(rates[k].open, digits) + ","
                   + SafeDoubleStr(rates[k].high, digits) + ","
                   + SafeDoubleStr(rates[k].low, digits) + ","
                   + SafeDoubleStr(rates[k].close, digits) + "]";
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

   // 同步镜像一份到 FILE_COMMON 方便交易笔记直接读取
   bool mirrored = CopyLocalFileToCommon(TPL_LOCAL_FILE_PATH, TPL_COMMON_PATH);
   MqlDateTime dt;
   TimeToStruct(TimeLocal(), dt);
   string hhmmss = StringFormat("%02d:%02d:%02d", dt.hour, dt.min, dt.sec);

   if(mirrored)
      UpdateStatusLabel("模板已导出: TradingNotes\\chart_template.tpl (" + hhmmss + ")", clrDeepSkyBlue);
   else
      UpdateStatusLabel("模板已保存到 MQL5\\Files\\TradingNotes (" + hhmmss + ")", clrDeepSkyBlue);

   Print("Tredfolio 图表模板已保存: MQL5\\Files\\TradingNotes\\chart_template.tpl",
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
