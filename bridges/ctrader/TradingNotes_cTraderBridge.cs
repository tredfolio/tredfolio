// ============================================================================
// TradingNotes_cTraderBridge.cs
// TradingNotes Official Read-Only Order Sync Bridge for cTrader Automate (cBot)
// 100% 只读订单同步桥接插件 — 零下单权限 / 零网络请求 / 仅写本地 JSON 文件
//
// 【安全承诺 / Security Guarantee】
// 1. 本脚本绝对只读，绝不调用任何 ExecuteMarketOrder / ClosePosition /
//    ModifyPosition / PlaceLimitOrder / PlaceStopOrder 等交易指令函数。
// 2. 零网络外联，绝不上传账户密码、资金余额或任何隐私信息。
// 3. 仅将当前持仓、历史平仓与轻量级实时盘面报价以原子写盘方式输出至本地通用目录：
//    %LOCALAPPDATA%\TradingNotes\BridgeInbox\orders\orders_ctrader_<AccountNumber>.json
//    %LOCALAPPDATA%\TradingNotes\BridgeInbox\quotes\quotes_ctrader_<AccountNumber>.json
//
// 【安装方法 / Quick Install】
// 1. 打开 cTrader -> 左侧「Automate (自动化)」->「cBots」->「新建 (New)」
// 2. 将本文件全部代码粘贴覆盖后点击「Build (编译)」
// 3. 添加实例到任意图表并点击「Start (启动)」即可自动同步到 TradingNotes
// ============================================================================

using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using cAlgo.API;

namespace cAlgo.Robots
{
    [Robot(TimeZone = TimeZones.UTC, AccessRights = AccessRights.FileSystem)]
    public class TradingNotes_cTraderBridge : Robot
    {
        private const string BridgeProtocol = "TradingNotes.OrderBridge.v1";
        private const string QuoteProtocol = "TradingNotes.QuoteFeed.v1";
        private const string BridgePlatform = "cTrader";
        private const int MaxQuoteSymbols = 40;

        [Parameter("同步历史天数 (History Days)", DefaultValue = 30, MinValue = 1, MaxValue = 3650)]
        public int HistoryDays { get; set; }

        [Parameter("保底巡检间隔秒数 (Sync Interval Sec)", DefaultValue = 5, MinValue = 1, MaxValue = 3600)]
        public int SyncIntervalSec { get; set; }

        [Parameter("同时导出当前持仓 (Include Open Positions)", DefaultValue = true)]
        public bool IncludeOpenPositions { get; set; }

        [Parameter("无点差缓存时回退当前点差 (Fallback Spread)", DefaultValue = false)]
        public bool FallbackCurrentSpread { get; set; }

        [Parameter("导出实时盘面报价 (Export Live Quotes)", DefaultValue = true)]
        public bool ExportQuotes { get; set; }

        [Parameter("报价刷新间隔秒数 (Quote Interval Sec)", DefaultValue = 3, MinValue = 1, MaxValue = 60)]
        public int QuoteIntervalSec { get; set; }

        [Parameter("额外关注品种 (逗号分隔, Watchlist)", DefaultValue = "XAUUSD,EURUSD,GBPUSD,USDJPY,US30,USTEC,NAS100,BTCUSD")]
        public string WatchlistSymbols { get; set; }

        private sealed class SpreadRecord
        {
            public double SpreadPips;
            public DateTime CapturedUtc;
        }

        private sealed class SlTpRecord
        {
            public double? StopLoss;
            public double? TakeProfit;
        }

        // 内存锁存：开仓瞬间的真实点差 (单位：Pips) 与最近已知止损止盈
        private readonly Dictionary<long, SpreadRecord> _spreadCache = new Dictionary<long, SpreadRecord>();
        private readonly Dictionary<long, SlTpRecord> _slTpCache = new Dictionary<long, SlTpRecord>();
        private readonly Dictionary<string, Bars> _m1BarsCache = new Dictionary<string, Bars>(StringComparer.OrdinalIgnoreCase);

        private string _ordersDir = string.Empty;
        private string _quotesDir = string.Empty;
        private string _cacheDir = string.Empty;
        private string _lastSignature = string.Empty;
        private bool _pendingSync;
        private DateTime _lastSyncUtc = DateTime.MinValue;
        private DateTime _lastOrderCheckUtc = DateTime.MinValue;
        private DateTime _lastQuoteExportUtc = DateTime.MinValue;

        protected override void OnStart()
        {
            InitializeDirectories();
            LoadSpreadCache();

            // 启动时先对已存在的持仓补录点差与止损止盈
            bool captured = CaptureOpenPositionSnapshots();
            if (captured)
                SaveSpreadCache();

            Positions.Opened += OnPositionOpened;
            Positions.Modified += OnPositionModified;
            Positions.Closed += OnPositionClosed;

            SyncOrdersToJson();
            _lastSignature = BuildStateSignature();
            _pendingSync = false;
            _lastOrderCheckUtc = DateTime.UtcNow;

            if (ExportQuotes)
            {
                ExportQuotesToJson();
                _lastQuoteExportUtc = DateTime.UtcNow;
            }

            // 以 1 秒轻量节拍统一调度订单巡检与每 3 秒实时报价推送
            Timer.Start(1);

            Print("TradingNotes 只读桥接插件 (cTrader) 已启动 | 账户: {0} | 券商: {1} | 订单目录: {2} | 实时报价: {3}",
                Account.Number, GetBrokerName(), _ordersDir, ExportQuotes ? "开启" : "关闭");
        }

        protected override void OnTimer()
        {
            DateTime nowUtc = DateTime.UtcNow;

            if ((nowUtc - _lastOrderCheckUtc).TotalSeconds >= Math.Max(1, SyncIntervalSec))
            {
                _lastOrderCheckUtc = nowUtc;
                bool captured = CaptureOpenPositionSnapshots();
                if (captured)
                    SaveSpreadCache();

                string currentSig = BuildStateSignature();
                if (captured || _pendingSync || !string.Equals(currentSig, _lastSignature, StringComparison.Ordinal))
                {
                    SyncOrdersToJson();
                    _lastSignature = currentSig;
                    _pendingSync = false;
                }
            }

            if (ExportQuotes && (nowUtc - _lastQuoteExportUtc).TotalSeconds >= Math.Max(1, QuoteIntervalSec))
            {
                ExportQuotesToJson();
                _lastQuoteExportUtc = nowUtc;
            }
        }

        protected override void OnStop()
        {
            Positions.Opened -= OnPositionOpened;
            Positions.Modified -= OnPositionModified;
            Positions.Closed -= OnPositionClosed;
            Timer.Stop();

            SaveSpreadCache();
            SyncOrdersToJson();

            Print("TradingNotes 只读桥接插件 (cTrader) 已安全停止。");
        }

        // ====================================================================
        // 实时持仓事件监听（仅只读观察，绝不执行任何交易指令）
        // ====================================================================

        private void OnPositionOpened(PositionOpenedEventArgs args)
        {
            if (args == null || args.Position == null)
                return;

            Position pos = args.Position;
            bool addedSpread = RecordSpreadIfMissing(pos.Id, pos.SymbolName);
            CacheSlTp(pos.Id, pos.StopLoss, pos.TakeProfit);

            if (addedSpread)
                SaveSpreadCache();

            TriggerThrottledSync();
        }

        private void OnPositionModified(PositionModifiedEventArgs args)
        {
            if (args == null || args.Position == null)
                return;

            Position pos = args.Position;
            CacheSlTp(pos.Id, pos.StopLoss, pos.TakeProfit);
            TriggerThrottledSync();
        }

        private void OnPositionClosed(PositionClosedEventArgs args)
        {
            if (args != null && args.Position != null)
            {
                Position pos = args.Position;
                CacheSlTp(pos.Id, pos.StopLoss, pos.TakeProfit);
            }

            // 平仓瞬间立即刷新，让交易笔记 1 秒内收到新平仓记录
            SyncOrdersToJson();
            _lastSignature = BuildStateSignature();
            _pendingSync = false;
        }

        private void TriggerThrottledSync()
        {
            _pendingSync = true;
            if ((DateTime.UtcNow - _lastSyncUtc).TotalSeconds >= 1.0)
            {
                SyncOrdersToJson();
                _lastSignature = BuildStateSignature();
                _pendingSync = false;
            }
        }

        // ====================================================================
        // 目录初始化与路径约定 (%LOCALAPPDATA%\TradingNotes\BridgeInbox)
        // ====================================================================

        private void InitializeDirectories()
        {
            string localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            string root = Path.Combine(localAppData, "TradingNotes", "BridgeInbox");
            _ordersDir = Path.Combine(root, "orders");
            _quotesDir = Path.Combine(root, "quotes");
            _cacheDir = Path.Combine(root, "cache");

            Directory.CreateDirectory(_ordersDir);
            Directory.CreateDirectory(_quotesDir);
            Directory.CreateDirectory(_cacheDir);
        }

        private string GetAccountSafeId()
        {
            return SanitizeFileToken(Account.Number.ToString(CultureInfo.InvariantCulture));
        }

        private string GetTargetJsonPath()
        {
            return Path.Combine(_ordersDir, "orders_ctrader_" + GetAccountSafeId() + ".json");
        }

        private string GetTempJsonPath()
        {
            return Path.Combine(_cacheDir, "orders_ctrader_" + GetAccountSafeId() + ".json.tmp");
        }

        private string GetQuotesTargetJsonPath()
        {
            return Path.Combine(_quotesDir, "quotes_ctrader_" + GetAccountSafeId() + ".json");
        }

        private string GetQuotesTempJsonPath()
        {
            return Path.Combine(_cacheDir, "quotes_ctrader_" + GetAccountSafeId() + ".json.tmp");
        }

        private string GetSpreadCachePath()
        {
            return Path.Combine(_cacheDir, "spread_cache_ctrader_" + GetAccountSafeId() + ".csv");
        }

        private string GetBrokerName()
        {
            string name = Account.BrokerName;
            return string.IsNullOrWhiteSpace(name) ? "cTrader" : name.Trim();
        }

        // ====================================================================
        // 开仓瞬间点差锁存与持久化
        // ====================================================================

        private bool CaptureOpenPositionSnapshots()
        {
            bool added = false;
            foreach (Position pos in Positions)
            {
                if (pos == null)
                    continue;
                if (RecordSpreadIfMissing(pos.Id, pos.SymbolName))
                    added = true;
                CacheSlTp(pos.Id, pos.StopLoss, pos.TakeProfit);
            }
            return added;
        }

        private bool RecordSpreadIfMissing(long positionId, string symbolName)
        {
            if (positionId <= 0 || _spreadCache.ContainsKey(positionId))
                return false;

            double? spreadPips = GetCurrentSpreadPips(symbolName);
            if (!spreadPips.HasValue)
                return false;

            _spreadCache[positionId] = new SpreadRecord
            {
                SpreadPips = spreadPips.Value,
                CapturedUtc = DateTime.UtcNow
            };
            return true;
        }

        private void CacheSlTp(long positionId, double? stopLoss, double? takeProfit)
        {
            if (positionId <= 0)
                return;

            SlTpRecord rec;
            if (!_slTpCache.TryGetValue(positionId, out rec))
            {
                rec = new SlTpRecord();
                _slTpCache[positionId] = rec;
            }

            if (stopLoss.HasValue && stopLoss.Value > 0)
                rec.StopLoss = stopLoss.Value;
            if (takeProfit.HasValue && takeProfit.Value > 0)
                rec.TakeProfit = takeProfit.Value;
        }

        private double? GetCurrentSpreadPips(string symbolName)
        {
            if (string.IsNullOrWhiteSpace(symbolName))
                return null;

            try
            {
                var sym = Symbols.GetSymbol(symbolName);
                if (sym == null)
                    return null;

                double spread = sym.Spread;
                if (double.IsNaN(spread) || double.IsInfinity(spread) || spread < 0)
                    return null;

                double unit = sym.PipSize > 0 ? sym.PipSize : sym.TickSize;
                if (unit <= 0)
                    return null;

                return Math.Round(spread / unit, 1, MidpointRounding.AwayFromZero);
            }
            catch
            {
                return null;
            }
        }

        private int GetSymbolDigits(string symbolName)
        {
            try
            {
                var sym = Symbols.GetSymbol(symbolName);
                if (sym != null && sym.Digits >= 0 && sym.Digits <= 10)
                    return sym.Digits;
            }
            catch
            {
                // Ignore symbol lookup errors for delisted symbols
            }
            return 5;
        }

        private void LoadSpreadCache()
        {
            _spreadCache.Clear();
            string path = GetSpreadCachePath();
            if (!File.Exists(path))
                return;

            try
            {
                string[] lines = File.ReadAllLines(path, Encoding.UTF8);
                DateTime cutoff = DateTime.UtcNow.AddDays(-Math.Max(HistoryDays + 30, 90));
                foreach (string rawLine in lines)
                {
                    if (string.IsNullOrWhiteSpace(rawLine))
                        continue;
                    string[] parts = rawLine.Split(',');
                    if (parts.Length < 2)
                        continue;

                    long posId;
                    double spreadPips;
                    if (!long.TryParse(parts[0], NumberStyles.Integer, CultureInfo.InvariantCulture, out posId) || posId <= 0)
                        continue;
                    if (!double.TryParse(parts[1], NumberStyles.Float, CultureInfo.InvariantCulture, out spreadPips) || spreadPips < 0)
                        continue;

                    DateTime capturedUtc = DateTime.UtcNow;
                    if (parts.Length >= 3)
                    {
                        long ticks;
                        if (long.TryParse(parts[2], NumberStyles.Integer, CultureInfo.InvariantCulture, out ticks) && ticks > 0)
                            capturedUtc = new DateTime(ticks, DateTimeKind.Utc);
                    }

                    if (capturedUtc >= cutoff)
                    {
                        _spreadCache[posId] = new SpreadRecord
                        {
                            SpreadPips = spreadPips,
                            CapturedUtc = capturedUtc
                        };
                    }
                }
            }
            catch
            {
                // Ignore corrupt cache files
            }
        }

        private void SaveSpreadCache()
        {
            try
            {
                Directory.CreateDirectory(_cacheDir);
                DateTime cutoff = DateTime.UtcNow.AddDays(-Math.Max(HistoryDays + 30, 90));
                var sb = new StringBuilder(1024);

                foreach (var kv in _spreadCache)
                {
                    if (kv.Value.CapturedUtc < cutoff)
                        continue;
                    sb.Append(kv.Key.ToString(CultureInfo.InvariantCulture))
                      .Append(',')
                      .Append(kv.Value.SpreadPips.ToString("0.#", CultureInfo.InvariantCulture))
                      .Append(',')
                      .Append(kv.Value.CapturedUtc.Ticks.ToString(CultureInfo.InvariantCulture))
                      .Append('\n');
                }

                File.WriteAllText(GetSpreadCachePath(), sb.ToString(), new UTF8Encoding(false));
            }
            catch
            {
                // Non-critical cache persistence error
            }
        }

        // ====================================================================
        // 状态指纹与 TradingNotes.OrderBridge.v1 原子写盘
        // ====================================================================

        private string BuildStateSignature()
        {
            int openCount = 0;
            long openIdSum = 0;
            double riskSum = 0.0;

            foreach (Position pos in Positions)
            {
                if (pos == null)
                    continue;
                openCount++;
                openIdSum += pos.Id;
                riskSum += pos.Quantity + (pos.StopLoss ?? 0.0) + (pos.TakeProfit ?? 0.0);
            }

            int histCount = History.Count;
            long lastCloseDealId = 0;
            long lastCloseTicks = 0;
            if (histCount > 0)
            {
                HistoricalTrade last = History[histCount - 1];
                if (last != null)
                {
                    lastCloseDealId = last.ClosingDealId;
                    lastCloseTicks = last.ClosingTime.Ticks;
                }
            }

            return string.Format(CultureInfo.InvariantCulture,
                "{0}|{1}|{2:F5}|{3}|{4}|{5}",
                openCount, openIdSum, riskSum, histCount, lastCloseDealId, lastCloseTicks);
        }

        private void SyncOrdersToJson()
        {
            try
            {
                Directory.CreateDirectory(_ordersDir);
                Directory.CreateDirectory(_cacheDir);

                string broker = GetBrokerName();
                string accountId = Account.Number.ToString(CultureInfo.InvariantCulture);
                DateTime nowLocal = DateTime.Now;
                DateTime cutoffUtc = DateTime.UtcNow.AddDays(-Math.Max(1, HistoryDays));

                // 统计同一 PositionId 的平仓笔数，区分整单平仓与分批平仓
                var closedTrades = new List<HistoricalTrade>();
                var posIdCounts = new Dictionary<long, int>();
                for (int i = History.Count - 1; i >= 0; i--)
                {
                    HistoricalTrade trade = History[i];
                    if (trade == null)
                        continue;

                    DateTime closeUtc = trade.ClosingTime.Kind == DateTimeKind.Utc
                        ? trade.ClosingTime
                        : DateTime.SpecifyKind(trade.ClosingTime, DateTimeKind.Utc);
                    if (closeUtc < cutoffUtc)
                        continue;

                    closedTrades.Add(trade);
                    int cnt;
                    posIdCounts.TryGetValue(trade.PositionId, out cnt);
                    posIdCounts[trade.PositionId] = cnt + 1;
                }

                var sb = new StringBuilder(4096);
                sb.Append("{\n");
                sb.Append("  \"protocol\": \"").Append(BridgeProtocol).Append("\",\n");
                sb.Append("  \"platform\": \"").Append(BridgePlatform).Append("\",\n");
                sb.Append("  \"broker\": \"").Append(JsonEscape(broker)).Append("\",\n");
                sb.Append("  \"account\": \"").Append(JsonEscape(accountId)).Append("\",\n");
                sb.Append("  \"exportedAt\": \"").Append(nowLocal.ToString("yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture)).Append("\",\n");
                sb.Append("  \"orders\": [\n");

                int written = 0;

                // 1. 最近 HistoryDays 天已平仓订单
                foreach (HistoricalTrade trade in closedTrades)
                {
                    int samePosCount;
                    posIdCounts.TryGetValue(trade.PositionId, out samePosCount);
                    string ticketId = samePosCount > 1
                        ? trade.PositionId.ToString(CultureInfo.InvariantCulture) + "-" + trade.ClosingDealId.ToString(CultureInfo.InvariantCulture)
                        : trade.PositionId.ToString(CultureInfo.InvariantCulture);

                    SlTpRecord slTp;
                    _slTpCache.TryGetValue(trade.PositionId, out slTp);

                    if (written > 0)
                        sb.Append(",\n");

                    AppendOrderJson(
                        sb,
                        ticketId: ticketId,
                        spreadLookupId: trade.PositionId,
                        symbol: trade.SymbolName,
                        broker: broker,
                        isClosed: true,
                        isBuy: trade.TradeType == TradeType.Buy,
                        lots: trade.Quantity,
                        entryPrice: trade.EntryPrice,
                        exitPrice: trade.ClosingPrice,
                        stopLoss: slTp != null ? slTp.StopLoss : null,
                        takeProfit: slTp != null ? slTp.TakeProfit : null,
                        pnlPips: trade.Pips,
                        netProfit: trade.NetProfit,
                        entryTimeUtc: trade.EntryTime,
                        exitTimeUtc: trade.ClosingTime,
                        label: trade.Label,
                        comment: trade.Comment);

                    written++;
                }

                // 2. 当前持仓订单
                if (IncludeOpenPositions)
                {
                    foreach (Position pos in Positions)
                    {
                        if (pos == null)
                            continue;

                        if (written > 0)
                            sb.Append(",\n");

                        AppendOrderJson(
                            sb,
                            ticketId: pos.Id.ToString(CultureInfo.InvariantCulture),
                            spreadLookupId: pos.Id,
                            symbol: pos.SymbolName,
                            broker: broker,
                            isClosed: false,
                            isBuy: pos.TradeType == TradeType.Buy,
                            lots: pos.Quantity,
                            entryPrice: pos.EntryPrice,
                            exitPrice: null,
                            stopLoss: pos.StopLoss,
                            takeProfit: pos.TakeProfit,
                            pnlPips: pos.Pips,
                            netProfit: pos.NetProfit,
                            entryTimeUtc: pos.EntryTime,
                            exitTimeUtc: null,
                            label: pos.Label,
                            comment: pos.Comment);

                        written++;
                    }
                }

                sb.Append(written > 0 ? "\n  ]\n}\n" : "  ]\n}\n");

                // 原子写盘：先写 cache\*.tmp，再原子替换至 orders\*.json
                string tmpPath = GetTempJsonPath();
                string targetPath = GetTargetJsonPath();
                File.WriteAllText(tmpPath, sb.ToString(), new UTF8Encoding(false));
                AtomicReplaceFile(tmpPath, targetPath);

                _lastSyncUtc = DateTime.UtcNow;
            }
            catch (Exception ex)
            {
                Print("TradingNotes cTrader 同步写入异常（将在下次巡检自动重试）: {0}", ex.Message);
            }
        }

        // ====================================================================
        // 轻量级实时盘面报价原子导出 (TradingNotes.QuoteFeed.v1)
        // 供 TradingNotes 虚空做单自动判定止盈/止损（含 M1 高低点防插针漏判）
        // ====================================================================

        private void ExportQuotesToJson()
        {
            try
            {
                Directory.CreateDirectory(_quotesDir);
                Directory.CreateDirectory(_cacheDir);

                List<string> quoteSymbols = CollectQuoteSymbols();
                if (quoteSymbols.Count == 0)
                    return;

                string broker = GetBrokerName();
                string nowIso = DateTime.Now.ToString("yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture);

                var sb = new StringBuilder(2048);
                sb.Append("{\n");
                sb.Append("  \"protocol\": \"").Append(QuoteProtocol).Append("\",\n");
                sb.Append("  \"platform\": \"").Append(BridgePlatform).Append("\",\n");
                sb.Append("  \"broker\": \"").Append(JsonEscape(broker)).Append("\",\n");
                sb.Append("  \"exportedAt\": \"").Append(nowIso).Append("\",\n");
                sb.Append("  \"quotes\": [\n");

                int written = 0;

                foreach (string symName in quoteSymbols)
                {
                    try
                    {
                        if (!Symbols.Exists(symName))
                            continue;

                        var sym = Symbols.GetSymbol(symName);
                        if (sym == null)
                            continue;

                        double bid = sym.Bid;
                        double ask = sym.Ask;
                        if (bid <= 0 || ask <= 0 || double.IsNaN(bid) || double.IsInfinity(bid) || double.IsNaN(ask) || double.IsInfinity(ask))
                            continue;

                        int digits = (sym.Digits >= 0 && sym.Digits <= 10) ? sym.Digits : 5;
                        string priceFmt = "F" + digits.ToString(CultureInfo.InvariantCulture);

                        double highVal;
                        double lowVal;
                        TryGetM1HighLow(symName, bid, ask, out highVal, out lowVal);

                        double point = sym.TickSize > 0 ? sym.TickSize : Math.Pow(10.0, -digits);
                        double rawSpread = (sym.Spread >= 0 && !double.IsNaN(sym.Spread) && !double.IsInfinity(sym.Spread))
                            ? sym.Spread
                            : Math.Max(0.0, ask - bid);
                        int spreadPoints = point > 0
                            ? (int)Math.Round(rawSpread / point, MidpointRounding.AwayFromZero)
                            : 0;

                        if (written > 0)
                            sb.Append(",\n");

                        sb.Append("    {\n");
                        sb.Append("      \"symbol\": \"").Append(JsonEscape(symName)).Append("\",\n");
                        sb.Append("      \"broker\": \"").Append(JsonEscape(broker)).Append("\",\n");
                        sb.Append("      \"platform\": \"").Append(BridgePlatform).Append("\",\n");
                        sb.Append("      \"bid\": ").Append(FormatSafeDouble(bid, priceFmt)).Append(",\n");
                        sb.Append("      \"ask\": ").Append(FormatSafeDouble(ask, priceFmt)).Append(",\n");
                        sb.Append("      \"high\": ").Append(FormatSafeDouble(highVal, priceFmt)).Append(",\n");
                        sb.Append("      \"low\": ").Append(FormatSafeDouble(lowVal, priceFmt)).Append(",\n");
                        sb.Append("      \"spreadPoints\": ").Append(spreadPoints.ToString(CultureInfo.InvariantCulture)).Append(",\n");
                        sb.Append("      \"updatedAt\": \"").Append(nowIso).Append("\"\n");
                        sb.Append("    }");

                        written++;
                    }
                    catch
                    {
                        // Skip individual unavailable symbol without interrupting other quotes
                    }
                }

                if (written == 0)
                    return;

                sb.Append("\n  ]\n}\n");

                string tmpPath = GetQuotesTempJsonPath();
                string targetPath = GetQuotesTargetJsonPath();
                File.WriteAllText(tmpPath, sb.ToString(), new UTF8Encoding(false));
                AtomicReplaceFile(tmpPath, targetPath);
            }
            catch
            {
                // Non-critical quote snapshot error will retry on next timer tick
            }
        }

        private List<string> CollectQuoteSymbols()
        {
            var result = new List<string>(MaxQuoteSymbols);
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            // 1. 当前图表品种优先
            AddUniqueSymbol(result, seen, SymbolName);

            // 2. 当前所有持仓品种
            foreach (Position pos in Positions)
            {
                if (pos == null)
                    continue;
                AddUniqueSymbol(result, seen, pos.SymbolName);
            }

            // 3. 常用关注品种列表（支持逗号/分号/空格分隔）
            if (!string.IsNullOrWhiteSpace(WatchlistSymbols))
            {
                string[] tokens = WatchlistSymbols.Split(new[] { ',', ';', ' ', '\t', '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);
                foreach (string token in tokens)
                {
                    AddUniqueSymbol(result, seen, token);
                }
            }

            return result;
        }

        private static void AddUniqueSymbol(List<string> list, HashSet<string> seen, string rawSymbol)
        {
            if (list.Count >= MaxQuoteSymbols || string.IsNullOrWhiteSpace(rawSymbol))
                return;

            string sym = rawSymbol.Trim();
            if (seen.Add(sym))
                list.Add(sym);
        }

        private void TryGetM1HighLow(string symName, double bid, double ask, out double highVal, out double lowVal)
        {
            highVal = Math.Max(bid, ask);
            lowVal = Math.Min(bid, ask);

            try
            {
                Bars m1Bars = null;
                if (string.Equals(symName, SymbolName, StringComparison.OrdinalIgnoreCase) && TimeFrame == TimeFrame.Minute)
                {
                    m1Bars = Bars;
                }
                else
                {
                    if (!_m1BarsCache.TryGetValue(symName, out m1Bars) || m1Bars == null)
                    {
                        m1Bars = MarketData.GetBars(TimeFrame.Minute, symName);
                        if (m1Bars != null)
                            _m1BarsCache[symName] = m1Bars;
                    }
                }

                if (m1Bars != null && m1Bars.Count > 0)
                {
                    double m1High = m1Bars.HighPrices.LastValue;
                    double m1Low = m1Bars.LowPrices.LastValue;
                    if (m1High > 0 && !double.IsNaN(m1High) && !double.IsInfinity(m1High))
                        highVal = Math.Max(m1High, bid);
                    if (m1Low > 0 && !double.IsNaN(m1Low) && !double.IsInfinity(m1Low))
                        lowVal = Math.Min(m1Low, bid);
                }
            }
            catch
            {
                // Fallback to live bid/ask if M1 bar series is not yet available
            }
        }

        private void AppendOrderJson(
            StringBuilder sb,
            string ticketId,
            long spreadLookupId,
            string symbol,
            string broker,
            bool isClosed,
            bool isBuy,
            double lots,
            double entryPrice,
            double? exitPrice,
            double? stopLoss,
            double? takeProfit,
            double pnlPips,
            double netProfit,
            DateTime entryTimeUtc,
            DateTime? exitTimeUtc,
            string label,
            string comment)
        {
            int digits = GetSymbolDigits(symbol);
            string priceFormat = "F" + digits.ToString(CultureInfo.InvariantCulture);

            string spreadJson = "null";
            string spreadSource = "unavailable";

            SpreadRecord cachedSpread;
            if (_spreadCache.TryGetValue(spreadLookupId, out cachedSpread))
            {
                spreadJson = FormatSafeDouble(cachedSpread.SpreadPips, "0.#");
                spreadSource = "captured";
            }
            else if (!isClosed || FallbackCurrentSpread)
            {
                double? liveSpread = GetCurrentSpreadPips(symbol);
                if (liveSpread.HasValue)
                {
                    spreadJson = FormatSafeDouble(liveSpread.Value, "0.#");
                    spreadSource = isClosed ? "current_reference" : "captured";
                }
            }

            string direction = isBuy ? "BUY" : "SELL";
            string statusStr = isClosed ? "closed" : "open";
            string execMode = !string.IsNullOrWhiteSpace(label) ? "ea" : "manual";
            string combinedComment = BuildCombinedComment(label, comment);
            string chartTf = FormatChartTimeframeCode();

            sb.Append("    {\n");
            sb.Append("      \"ticketId\": \"").Append(JsonEscape(ticketId)).Append("\",\n");
            sb.Append("      \"symbol\": \"").Append(JsonEscape(symbol ?? string.Empty)).Append("\",\n");
            sb.Append("      \"broker\": \"").Append(JsonEscape(broker)).Append("\",\n");
            sb.Append("      \"platform\": \"").Append(BridgePlatform).Append("\",\n");
            sb.Append("      \"timeframe\": \"").Append(JsonEscape(chartTf)).Append("\",\n");
            sb.Append("      \"isDemo\": ").Append(!Account.IsLive ? "true" : "false").Append(",\n");
            sb.Append("      \"status\": \"").Append(statusStr).Append("\",\n");
            sb.Append("      \"direction\": \"").Append(direction).Append("\",\n");
            sb.Append("      \"lots\": ").Append(FormatLots(lots)).Append(",\n");
            sb.Append("      \"entryPrice\": ").Append(FormatSafeDouble(entryPrice, priceFormat)).Append(",\n");
            sb.Append("      \"exitPrice\": ").Append(exitPrice.HasValue && exitPrice.Value > 0 ? FormatSafeDouble(exitPrice.Value, priceFormat) : "null").Append(",\n");
            sb.Append("      \"stopLoss\": ").Append(stopLoss.HasValue && stopLoss.Value > 0 ? FormatSafeDouble(stopLoss.Value, priceFormat) : "0").Append(",\n");
            sb.Append("      \"takeProfit\": ").Append(takeProfit.HasValue && takeProfit.Value > 0 ? FormatSafeDouble(takeProfit.Value, priceFormat) : "0").Append(",\n");
            sb.Append("      \"spreadPoints\": ").Append(spreadJson).Append(",\n");
            sb.Append("      \"spreadSource\": \"").Append(spreadSource).Append("\",\n");
            sb.Append("      \"pnlPoints\": ").Append(FormatSafeDouble(Math.Round(pnlPips, 1, MidpointRounding.AwayFromZero), "0.#")).Append(",\n");
            sb.Append("      \"realizedPnl\": ").Append(FormatSafeDouble(Math.Round(netProfit, 2, MidpointRounding.AwayFromZero), "0.00")).Append(",\n");
            sb.Append("      \"entryAt\": \"").Append(FormatLocalTimestamp(entryTimeUtc)).Append("\",\n");
            sb.Append("      \"exitAt\": \"").Append(exitTimeUtc.HasValue ? FormatLocalTimestamp(exitTimeUtc.Value) : string.Empty).Append("\",\n");
            sb.Append("      \"magicNumber\": 0,\n");
            sb.Append("      \"executionMode\": \"").Append(execMode).Append("\",\n");
            sb.Append("      \"comment\": \"").Append(JsonEscape(combinedComment)).Append("\"\n");
            sb.Append("    }");
        }

        private string FormatChartTimeframeCode()
        {
            if (TimeFrame == TimeFrame.Minute) return "M1";
            if (TimeFrame == TimeFrame.Minute5) return "M5";
            if (TimeFrame == TimeFrame.Minute15) return "M15";
            if (TimeFrame == TimeFrame.Minute30) return "M30";
            if (TimeFrame == TimeFrame.Hour) return "H1";
            if (TimeFrame == TimeFrame.Hour4) return "H4";
            if (TimeFrame == TimeFrame.Daily) return "D1";
            if (TimeFrame == TimeFrame.Weekly) return "W1";
            if (TimeFrame == TimeFrame.Monthly) return "MN1";
            return TimeFrame != null ? TimeFrame.ToString() : string.Empty;
        }

        private static string BuildCombinedComment(string label, string comment)
        {
            string l = string.IsNullOrWhiteSpace(label) ? string.Empty : label.Trim();
            string c = string.IsNullOrWhiteSpace(comment) ? string.Empty : comment.Trim();
            if (l.Length > 0 && c.Length > 0)
                return "[" + l + "] " + c;
            return l.Length > 0 ? "[cBot:" + l + "]" : c;
        }

        private static void AtomicReplaceFile(string tmpPath, string targetPath)
        {
            try
            {
                if (File.Exists(targetPath))
                    File.Replace(tmpPath, targetPath, null);
                else
                    File.Move(tmpPath, targetPath);
            }
            catch
            {
                File.Copy(tmpPath, targetPath, true);
                try { File.Delete(tmpPath); } catch { }
            }
        }

        private static string FormatLocalTimestamp(DateTime dt)
        {
            if (dt == DateTime.MinValue)
                return string.Empty;
            DateTime utc = dt.Kind == DateTimeKind.Utc ? dt : DateTime.SpecifyKind(dt, DateTimeKind.Utc);
            return utc.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture);
        }

        private static string FormatLots(double lots)
        {
            if (double.IsNaN(lots) || double.IsInfinity(lots) || lots <= 0)
                return "0.00";
            if (Math.Abs(lots * 100.0 - Math.Round(lots * 100.0)) > 0.0001)
                return lots.ToString("0.####", CultureInfo.InvariantCulture);
            return lots.ToString("0.00", CultureInfo.InvariantCulture);
        }

        private static string FormatSafeDouble(double val, string format)
        {
            if (double.IsNaN(val) || double.IsInfinity(val))
                return "0";
            return val.ToString(format, CultureInfo.InvariantCulture);
        }

        private static string SanitizeFileToken(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw))
                return "default";

            var sb = new StringBuilder(raw.Length);
            foreach (char ch in raw.Trim())
            {
                if (char.IsLetterOrDigit(ch) || ch == '-' || ch == '_')
                    sb.Append(ch);
                else
                    sb.Append('_');
            }
            return sb.Length > 0 ? sb.ToString() : "default";
        }

        private static string JsonEscape(string text)
        {
            if (string.IsNullOrEmpty(text))
                return string.Empty;

            var sb = new StringBuilder(text.Length + 8);
            for (int i = 0; i < text.Length; i++)
            {
                char ch = text[i];
                switch (ch)
                {
                    case '"': sb.Append("\\\""); break;
                    case '\\': sb.Append("\\\\"); break;
                    case '\b': sb.Append("\\b"); break;
                    case '\f': sb.Append("\\f"); break;
                    case '\n': sb.Append("\\n"); break;
                    case '\r': sb.Append("\\r"); break;
                    case '\t': sb.Append("\\t"); break;
                    default:
                        if (ch < 32)
                            sb.AppendFormat(CultureInfo.InvariantCulture, "\\u{0:X4}", (int)ch);
                        else
                            sb.Append(ch);
                        break;
                }
            }
            return sb.ToString();
        }
    }
}
