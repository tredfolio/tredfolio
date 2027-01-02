// ============================================================================
// Tredfolio_ATASBridge.cs (v1.0 — ATAS 8.x Read-Only Bridge)
// Tredfolio Official Open-Source Read-Only Order, Quote & OHLC Bridge for ATAS 8
// 100% 只读订单、报价与 K 线同步桥接指标 — 零下单权限 / 零网络外联 / 仅写本地 JSON
//
// 【安全承诺 / Security Guarantee】
// 1. 本指标仅继承 ATAS.Indicators.Indicator（纯只读观测层），绝不调用任何
//    OpenOrder / CancelOrder / ModifyOrder / ClosePosition / CancelAllOrders 等交易指令。
// 2. 零网络外联，绝不读取或传输登录密码、券商密钥、Rithmic/CQG 凭据或资金密码。
// 3. 仅读取当前图表与账户的只读成交/K 线，按公开协议原子写入本机用户目录：
//    - %LOCALAPPDATA%\TradingNotes\BridgeInbox\orders\orders_atas_<AccountId>.json
//    - %LOCALAPPDATA%\TradingNotes\BridgeInbox\quotes\quotes_atas_<AccountId>.json
//    - %LOCALAPPDATA%\TradingNotes\BridgeInbox\bars\bars_atas_<Symbol>_<TF>.json
//
// 【一键安装 / Quick Install (ATAS 8)】
// 1. 双击同目录下的 Compile_ATAS8_Bridge.cmd（自动定位本机 ATAS 8 安装目录、编译并复制到
//    ATAS Indicators 文件夹）。
// 2. 重启 ATAS 8 → 任意图表右键 Indicators → Custom → 添加 "Tredfolio Read-Only Bridge (ATAS 8)"。
// 3. Tredfolio 桌面端将通过本地 BridgeInbox 自动实时同步成交、报价与 K 线。
//
// License: MIT (Open-Bridge Transparency Model — https://tredfolio.com/opensource.html)
// ============================================================================

using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.ComponentModel.DataAnnotations;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Text;
using ATAS.DataFeedsCore;
using ATAS.Indicators;

namespace Tredfolio.Bridges.ATAS
{
    [DisplayName("Tredfolio Read-Only Bridge (ATAS 8)")]
    [Description("Tredfolio official 100% read-only order, quote & OHLC bridge for ATAS 8. Zero order APIs, zero network calls.")]
    public class Tredfolio_ATASBridge : Indicator
    {
        private const string OrderProtocol = "TradingNotes.OrderBridge.v1";
        private const string QuoteProtocol = "TradingNotes.QuoteFeed.v1";
        private const string BarsProtocol = "TradingNotes.LiveBars.v1";
        private const string BridgePlatform = "ATAS 8";
        private const string BridgeVersion = "1.0";

        private static readonly object QuoteFileLock = new object();
        private static readonly Dictionary<string, QuoteSnapshot> SharedQuotes =
            new Dictionary<string, QuoteSnapshot>(StringComparer.OrdinalIgnoreCase);

        private readonly object _exportLock = new object();
        private readonly string _ordersDir;
        private readonly string _quotesDir;
        private readonly string _barsDir;
        private readonly string _cacheDir;

        private DateTime _lastOrderExportUtc = DateTime.MinValue;
        private DateTime _lastQuoteExportUtc = DateTime.MinValue;
        private DateTime _lastBarsExportUtc = DateTime.MinValue;
        private int _lastExportedTradeCount = -1;
        private decimal _lastOpenVolume = decimal.MinValue;
        private int _lastExportedBarCount = -1;

        private decimal _minuteHigh;
        private decimal _minuteLow;
        private int _minuteKey = -1;

        #region User Parameters (Read-Only Controls)

        [Display(Name = "History Days / 同步历史天数", GroupName = "Tredfolio Bridge", Order = 10,
            Description = "Export closed round-trip trades from the last N days (default 30).")]
        [Range(1, 3650)]
        public int HistoryDays { get; set; } = 30;

        [Display(Name = "Include Open Position / 导出当前持仓", GroupName = "Tredfolio Bridge", Order = 20,
            Description = "Also export the currently open position for real-time tracking.")]
        public bool IncludeOpenPositions { get; set; } = true;

        [Display(Name = "Export Live Quotes / 导出实时报价", GroupName = "Tredfolio Bridge", Order = 30,
            Description = "Export throttled live price snapshots for Tredfolio Shadow Trade TP/SL checks.")]
        public bool ExportQuotes { get; set; } = true;

        [Display(Name = "Export OHLC Bars / 导出图表 K 线", GroupName = "Tredfolio Bridge", Order = 40,
            Description = "Export read-only chart OHLC bars for Tredfolio screenshot-free charts & 18ms History Match.")]
        public bool ExportBars { get; set; } = true;

        [Display(Name = "Max Bars to Export / 最大 K 线导出根数", GroupName = "Tredfolio Bridge", Order = 50,
            Description = "How many recent chart bars to cache locally (600 recommended; up to 5000).")]
        [Range(100, 5000)]
        public int MaxBarsToExport { get; set; } = 600;

        [Display(Name = "Export Interval (Sec) / 刷新节流秒数", GroupName = "Tredfolio Bridge", Order = 60,
            Description = "Minimum seconds between periodic quote/bar disk writes (default 3s).")]
        [Range(1, 60)]
        public int ExportIntervalSec { get; set; } = 3;

        [Display(Name = "Force Demo Tag / 强制标记为模拟盘", GroupName = "Tredfolio Bridge", Order = 70,
            Description = "Auto-detected for Sim/Demo/Replay accounts; enable to force Sandbox tagging.")]
        public bool ForceDemoSandbox { get; set; } = false;

        #endregion

        private sealed class QuoteSnapshot
        {
            public string Symbol = "";
            public string Broker = "";
            public double Bid;
            public double Ask;
            public double High;
            public double Low;
            public int SpreadPoints;
            public int Digits;
            public DateTime UpdatedLocal;
        }

        private sealed class FillItem
        {
            public string Id = "";
            public string OrderId = "";
            public string Symbol = "";
            public string AccountId = "";
            public bool IsBuy;
            public decimal Volume;
            public decimal Price;
            public decimal Commission;
            public DateTime TimeUtc;
            public string Comment = "";
        }

        private sealed class OpenLot
        {
            public bool IsLong;
            public decimal RemainingQty;
            public decimal EntryPrice;
            public DateTime EntryTimeUtc;
            public decimal CommissionPerUnit;
            public string EntryId = "";
            public string Comment = "";
        }

        private sealed class BridgeOrderRecord
        {
            public string TicketId = "";
            public string Symbol = "";
            public string Broker = "";
            public string AccountId = "";
            public bool IsDemo;
            public bool IsClosed;
            public bool IsLong;
            public double Lots;
            public double EntryPrice;
            public double? ExitPrice;
            public double? PnlPoints;
            public double? RealizedPnl;
            public DateTime EntryAtUtc;
            public DateTime? ExitAtUtc;
            public string Timeframe = "";
            public string Comment = "";
            public int Digits;
        }

        public Tredfolio_ATASBridge() : base(true)
        {
            DenyToChangePanel = true;
            DataSeries[0].IsHidden = true;

            var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            var inboxRoot = Path.Combine(localAppData, "TradingNotes", "BridgeInbox");
            _ordersDir = Path.Combine(inboxRoot, "orders");
            _quotesDir = Path.Combine(inboxRoot, "quotes");
            _barsDir = Path.Combine(inboxRoot, "bars");
            _cacheDir = Path.Combine(inboxRoot, "cache");

            EnsureDirectories();
        }

        protected override void OnInitialize()
        {
            EnsureDirectories();
            TryExportOrders(force: true);
        }

        protected override void OnCalculate(int bar, decimal value)
        {
            // Only act on the live/latest bar to stay zero-overhead during historical chart loading
            if (bar < CurrentBar - 1)
                return;

            var nowUtc = DateTime.UtcNow;

            if (ExportQuotes)
                TryExportQuoteThrottled(bar, nowUtc);

            if (ExportBars)
                TryExportBarsThrottled(nowUtc);

            // Periodic passive check for fills/positions (covers both live fills and historical session fills)
            if ((nowUtc - _lastOrderExportUtc).TotalSeconds >= Math.Max(2, ExportIntervalSec))
                TryExportOrders(force: false);
        }

        // Real-time read-only hooks (safe across ATAS 8 builds)
        protected override void OnNewMyTrade(MyTrade myTrade)
        {
            base.OnNewMyTrade(myTrade);
            TryExportOrders(force: true);
        }

        protected override void OnPositionChanged(Position position)
        {
            base.OnPositionChanged(position);
            TryExportOrders(force: true);
        }

        protected override void OnPortfolioSelected(Portfolio portfolio)
        {
            base.OnPortfolioSelected(portfolio);
            TryExportOrders(force: true);
        }

        // ====================================================================
        // 1. Orders Export (TradingNotes.OrderBridge.v1) — FIFO Round-Trip
        // ====================================================================

        private void TryExportOrders(bool force)
        {
            lock (_exportLock)
            {
                try
                {
                    var tm = TradingManager;
                    if (tm == null) return;

                    var rawTrades = tm.MyTrades?.Where(t => t != null).ToList() ?? new List<MyTrade>();
                    var pos = tm.Position;
                    var openVol = pos != null ? ReadDecimalProp(pos, "Volume", "CurrentPosition", "OpenVolume") : 0m;

                    if (!force
                        && rawTrades.Count == _lastExportedTradeCount
                        && openVol == _lastOpenVolume
                        && (DateTime.UtcNow - _lastOrderExportUtc).TotalSeconds < 15)
                    {
                        return;
                    }

                    var accountId = ResolveAccountId(tm);
                    var broker = ResolveBrokerName(tm);
                    var isDemo = ForceDemoSandbox || DetectIsDemoAccount(accountId, broker, tm.Portfolio);
                    var chartSymbol = ResolveSymbol(tm);
                    var tf = ResolveNormalizedTimeframe();
                    var tickSize = ResolveTickSize();
                    var tickCost = ResolveTickCost(tm);
                    var digits = ResolvePriceDigits(tickSize);
                    var cutoffUtc = DateTime.UtcNow.AddDays(-Math.Max(1, HistoryDays));

                    var fills = new List<FillItem>(rawTrades.Count);
                    foreach (var t in rawTrades)
                    {
                        var fill = ExtractFill(t, chartSymbol, accountId);
                        if (fill != null)
                            fills.Add(fill);
                    }
                    fills.Sort((a, b) =>
                    {
                        var cmp = a.TimeUtc.CompareTo(b.TimeUtc);
                        return cmp != 0 ? cmp : string.CompareOrdinal(a.Id, b.Id);
                    });

                    var records = BuildFifoRecords(
                        fills, broker, accountId, isDemo, tf, tickSize, tickCost, digits, cutoffUtc, pos);

                    EnsureDirectories();
                    var safeAcct = SanitizeFileToken(accountId);
                    var tmpPath = Path.Combine(_cacheDir, "orders_atas_" + safeAcct + ".json.tmp");
                    var targetPath = Path.Combine(_ordersDir, "orders_atas_" + safeAcct + ".json");

                    var json = SerializeOrdersPayload(broker, accountId, isDemo, records);
                    File.WriteAllText(tmpPath, json, new UTF8Encoding(false));
                    AtomicReplaceFile(tmpPath, targetPath);

                    _lastExportedTradeCount = rawTrades.Count;
                    _lastOpenVolume = openVol;
                    _lastOrderExportUtc = DateTime.UtcNow;
                }
                catch
                {
                    // Never disturb the trader's ATAS chart on transient I/O errors
                }
            }
        }

        private List<BridgeOrderRecord> BuildFifoRecords(
            List<FillItem> fills,
            string broker,
            string accountId,
            bool isDemo,
            string tf,
            decimal tickSize,
            decimal tickCost,
            int digits,
            DateTime cutoffUtc,
            Position? livePos)
        {
            var records = new List<BridgeOrderRecord>();
            var openBySymbol = new Dictionary<string, Queue<OpenLot>>(StringComparer.OrdinalIgnoreCase);

            foreach (var f in fills)
            {
                if (f.Volume <= 0 || f.Price <= 0) continue;
                if (!openBySymbol.TryGetValue(f.Symbol, out var queue))
                {
                    queue = new Queue<OpenLot>();
                    openBySymbol[f.Symbol] = queue;
                }

                var qtyLeft = f.Volume;
                var commPerUnit = f.Volume > 0 ? f.Commission / f.Volume : 0m;

                // Close opposite-side lots first (strict FIFO)
                while (qtyLeft > 0 && queue.Count > 0 && queue.Peek().IsLong != f.IsBuy)
                {
                    var lot = queue.Peek();
                    var matched = Math.Min(qtyLeft, lot.RemainingQty);
                    var priceDiff = lot.IsLong ? (f.Price - lot.EntryPrice) : (lot.EntryPrice - f.Price);
                    double? pnlTicks = tickSize > 0 ? (double)(priceDiff / tickSize) : null;

                    double? realizedPnl = null;
                    if (tickSize > 0 && tickCost > 0)
                    {
                        var gross = (priceDiff / tickSize) * tickCost * matched;
                        var totalComm = (lot.CommissionPerUnit + commPerUnit) * matched;
                        realizedPnl = (double)(gross - totalComm);
                    }

                    if (f.TimeUtc >= cutoffUtc)
                    {
                        records.Add(new BridgeOrderRecord
                        {
                            TicketId = $"ATAS-{SanitizeToken(accountId)}-{lot.EntryId}-{f.Id}",
                            Symbol = f.Symbol,
                            Broker = broker,
                            AccountId = accountId,
                            IsDemo = isDemo,
                            IsClosed = true,
                            IsLong = lot.IsLong,
                            Lots = (double)matched,
                            EntryPrice = (double)lot.EntryPrice,
                            ExitPrice = (double)f.Price,
                            PnlPoints = pnlTicks,
                            RealizedPnl = realizedPnl,
                            EntryAtUtc = lot.EntryTimeUtc,
                            ExitAtUtc = f.TimeUtc,
                            Timeframe = tf,
                            Comment = string.IsNullOrWhiteSpace(f.Comment) ? lot.Comment : f.Comment,
                            Digits = digits
                        });
                    }

                    lot.RemainingQty -= matched;
                    qtyLeft -= matched;
                    if (lot.RemainingQty <= 0.0000001m)
                        queue.Dequeue();
                }

                // Any remaining quantity opens/adds to position
                if (qtyLeft > 0.0000001m)
                {
                    queue.Enqueue(new OpenLot
                    {
                        IsLong = f.IsBuy,
                        RemainingQty = qtyLeft,
                        EntryPrice = f.Price,
                        EntryTimeUtc = f.TimeUtc,
                        CommissionPerUnit = commPerUnit,
                        EntryId = f.Id,
                        Comment = f.Comment
                    });
                }
            }

            // Export still-open positions if enabled
            if (IncludeOpenPositions)
            {
                foreach (var kv in openBySymbol)
                {
                    foreach (var lot in kv.Value)
                    {
                        if (lot.RemainingQty <= 0.0000001m) continue;
                        records.Add(new BridgeOrderRecord
                        {
                            TicketId = $"ATAS-OPEN-{SanitizeToken(accountId)}-{lot.EntryId}",
                            Symbol = kv.Key,
                            Broker = broker,
                            AccountId = accountId,
                            IsDemo = isDemo,
                            IsClosed = false,
                            IsLong = lot.IsLong,
                            Lots = (double)lot.RemainingQty,
                            EntryPrice = (double)lot.EntryPrice,
                            ExitPrice = null,
                            PnlPoints = null,
                            RealizedPnl = null,
                            EntryAtUtc = lot.EntryTimeUtc,
                            ExitAtUtc = null,
                            Timeframe = tf,
                            Comment = lot.Comment,
                            Digits = digits
                        });
                    }
                }
            }

            return records;
        }

        private static string SerializeOrdersPayload(string broker, string accountId, bool isDemo, List<BridgeOrderRecord> orders)
        {
            var nowIso = DateTime.UtcNow.ToString("yyyy-MM-ddTHH:mm:ssZ", CultureInfo.InvariantCulture);
            var sb = new StringBuilder(2048);
            sb.Append("{\n");
            sb.Append("  \"protocol\": \"").Append(OrderProtocol).Append("\",\n");
            sb.Append("  \"platform\": \"").Append(BridgePlatform).Append("\",\n");
            sb.Append("  \"bridgeVersion\": \"").Append(BridgeVersion).Append("\",\n");
            sb.Append("  \"broker\": \"").Append(JsonEscapeAscii(broker)).Append("\",\n");
            sb.Append("  \"account\": \"").Append(JsonEscapeAscii(accountId)).Append("\",\n");
            sb.Append("  \"isDemo\": ").Append(isDemo ? "true" : "false").Append(",\n");
            sb.Append("  \"exportedAt\": \"").Append(nowIso).Append("\",\n");
            sb.Append("  \"orders\": [\n");

            for (int i = 0; i < orders.Count; i++)
            {
                var o = orders[i];
                var fmt = "F" + Math.Clamp(o.Digits, 0, 8).ToString(CultureInfo.InvariantCulture);
                if (i > 0) sb.Append(",\n");

                sb.Append("    {\n");
                sb.Append("      \"ticketId\": \"").Append(JsonEscapeAscii(o.TicketId)).Append("\",\n");
                sb.Append("      \"symbol\": \"").Append(JsonEscapeAscii(o.Symbol)).Append("\",\n");
                sb.Append("      \"broker\": \"").Append(JsonEscapeAscii(o.Broker)).Append("\",\n");
                sb.Append("      \"brokerAccountId\": \"").Append(JsonEscapeAscii(o.AccountId)).Append("\",\n");
                sb.Append("      \"platform\": \"").Append(BridgePlatform).Append("\",\n");
                sb.Append("      \"isDemo\": ").Append(o.IsDemo ? "true" : "false").Append(",\n");
                sb.Append("      \"status\": \"").Append(o.IsClosed ? "closed" : "open").Append("\",\n");
                sb.Append("      \"direction\": \"").Append(o.IsLong ? "long" : "short").Append("\",\n");
                sb.Append("      \"directionCode\": \"").Append(o.IsLong ? "long" : "short").Append("\",\n");
                sb.Append("      \"lots\": ").Append(FormatSafeDouble(o.Lots, "0.####")).Append(",\n");
                sb.Append("      \"entryPrice\": ").Append(FormatSafeDouble(o.EntryPrice, fmt)).Append(",\n");
                sb.Append("      \"exitPrice\": ").Append(o.ExitPrice.HasValue ? FormatSafeDouble(o.ExitPrice.Value, fmt) : "null").Append(",\n");
                sb.Append("      \"stopLoss\": null,\n");
                sb.Append("      \"takeProfit\": null,\n");
                sb.Append("      \"spreadPoints\": null,\n");
                sb.Append("      \"spreadSource\": \"unavailable\",\n");
                sb.Append("      \"pnlPoints\": ").Append(o.PnlPoints.HasValue ? FormatSafeDouble(o.PnlPoints.Value, "0.##") : "null").Append(",\n");
                sb.Append("      \"realizedPnl\": ").Append(o.RealizedPnl.HasValue ? FormatSafeDouble(o.RealizedPnl.Value, "0.00") : "null").Append(",\n");
                sb.Append("      \"entryAt\": \"").Append(o.EntryAtUtc.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture)).Append("\",\n");
                sb.Append("      \"exitAt\": \"").Append(o.ExitAtUtc.HasValue ? o.ExitAtUtc.Value.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture) : "").Append("\",\n");
                sb.Append("      \"timeframe\": \"").Append(JsonEscapeAscii(o.Timeframe)).Append("\",\n");
                sb.Append("      \"magicNumber\": 0,\n");
                sb.Append("      \"executionMode\": \"manual\",\n");
                sb.Append("      \"comment\": \"").Append(JsonEscapeAscii(o.Comment)).Append("\"\n");
                sb.Append("    }");
            }

            sb.Append("\n  ]\n}\n");
            return sb.ToString();
        }

        // ====================================================================
        // 2. Live Quotes Export (TradingNotes.QuoteFeed.v1)
        // ====================================================================

        private void TryExportQuoteThrottled(int bar, DateTime nowUtc)
        {
            try
            {
                var candle = GetCandle(bar);
                if (candle == null || candle.Close <= 0) return;

                var mKey = nowUtc.Hour * 60 + nowUtc.Minute;
                if (mKey != _minuteKey)
                {
                    _minuteKey = mKey;
                    _minuteHigh = candle.High;
                    _minuteLow = candle.Low;
                }
                else
                {
                    if (candle.High > _minuteHigh) _minuteHigh = candle.High;
                    if (candle.Low < _minuteLow || _minuteLow <= 0) _minuteLow = candle.Low;
                }

                if ((nowUtc - _lastQuoteExportUtc).TotalSeconds < Math.Max(1, ExportIntervalSec))
                    return;

                var symbol = ResolveSymbol(TradingManager);
                if (string.IsNullOrWhiteSpace(symbol)) return;

                var broker = ResolveBrokerName(TradingManager);
                var accountId = ResolveAccountId(TradingManager);
                var tickSize = ResolveTickSize();
                var digits = ResolvePriceDigits(tickSize, TradingManager);
                var last = (double)candle.Close;

                var secBid = TradingManager?.Security != null ? (double)ReadDecimalProp(TradingManager.Security, "BestBidPrice") : 0d;
                var secAsk = TradingManager?.Security != null ? (double)ReadDecimalProp(TradingManager.Security, "BestAskPrice") : 0d;
                var bid = secBid > 0 ? secBid : last;
                var ask = secAsk > 0 ? secAsk : last;
                var spreadPts = (tickSize > 0 && ask > bid) ? (int)Math.Round((ask - bid) / (double)tickSize) : 0;

                var snap = new QuoteSnapshot
                {
                    Symbol = symbol,
                    Broker = broker,
                    Bid = bid,
                    Ask = ask,
                    High = (double)Math.Max(_minuteHigh, candle.High),
                    Low = (double)(_minuteLow > 0 ? Math.Min(_minuteLow, candle.Low) : candle.Low),
                    SpreadPoints = spreadPts,
                    Digits = digits,
                    UpdatedLocal = DateTime.Now
                };

                var safeAcct = SanitizeFileToken(accountId);
                var tmpPath = Path.Combine(_cacheDir, "quotes_atas_" + safeAcct + ".json.tmp");
                var targetPath = Path.Combine(_quotesDir, "quotes_atas_" + safeAcct + ".json");

                lock (QuoteFileLock)
                {
                    EnsureDirectories();
                    SharedQuotes[symbol] = snap;

                    var staleCutoff = DateTime.Now.AddMinutes(-10);
                    var active = SharedQuotes.Values.Where(q => q.UpdatedLocal >= staleCutoff).ToList();
                    var json = SerializeQuotesPayload(broker, active);
                    File.WriteAllText(tmpPath, json, new UTF8Encoding(false));
                    AtomicReplaceFile(tmpPath, targetPath);
                }

                _lastQuoteExportUtc = nowUtc;
            }
            catch
            {
                // Ignore transient quote write error
            }
        }

        private static string SerializeQuotesPayload(string broker, List<QuoteSnapshot> quotes)
        {
            var nowIso = DateTime.Now.ToString("yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture);
            var sb = new StringBuilder(1024);
            sb.Append("{\n");
            sb.Append("  \"protocol\": \"").Append(QuoteProtocol).Append("\",\n");
            sb.Append("  \"platform\": \"").Append(BridgePlatform).Append("\",\n");
            sb.Append("  \"broker\": \"").Append(JsonEscapeAscii(broker)).Append("\",\n");
            sb.Append("  \"exportedAt\": \"").Append(nowIso).Append("\",\n");
            sb.Append("  \"quotes\": [\n");

            for (int i = 0; i < quotes.Count; i++)
            {
                var q = quotes[i];
                var fmt = "F" + Math.Clamp(q.Digits, 0, 8).ToString(CultureInfo.InvariantCulture);
                if (i > 0) sb.Append(",\n");

                sb.Append("    {\n");
                sb.Append("      \"symbol\": \"").Append(JsonEscapeAscii(q.Symbol)).Append("\",\n");
                sb.Append("      \"broker\": \"").Append(JsonEscapeAscii(q.Broker)).Append("\",\n");
                sb.Append("      \"platform\": \"").Append(BridgePlatform).Append("\",\n");
                sb.Append("      \"bid\": ").Append(FormatSafeDouble(q.Bid, fmt)).Append(",\n");
                sb.Append("      \"ask\": ").Append(FormatSafeDouble(q.Ask, fmt)).Append(",\n");
                sb.Append("      \"high\": ").Append(FormatSafeDouble(q.High, fmt)).Append(",\n");
                sb.Append("      \"low\": ").Append(FormatSafeDouble(q.Low, fmt)).Append(",\n");
                sb.Append("      \"spreadPoints\": ").Append(q.SpreadPoints.ToString(CultureInfo.InvariantCulture)).Append(",\n");
                sb.Append("      \"updatedAt\": \"").Append(q.UpdatedLocal.ToString("yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture)).Append("\"\n");
                sb.Append("    }");
            }

            sb.Append("\n  ]\n}\n");
            return sb.ToString();
        }

        // ====================================================================
        // 3. Live OHLC Bars Export (TradingNotes.LiveBars.v1)
        // ====================================================================

        private void TryExportBarsThrottled(DateTime nowUtc)
        {
            try
            {
                if (CurrentBar <= 2) return;
                var minInterval = Math.Max(5, ExportIntervalSec * 2);
                if ((nowUtc - _lastBarsExportUtc).TotalSeconds < minInterval && CurrentBar == _lastExportedBarCount)
                    return;

                var symbol = ResolveSymbol(TradingManager);
                var tf = ResolveNormalizedTimeframe();
                if (string.IsNullOrWhiteSpace(symbol) || string.IsNullOrWhiteSpace(tf)) return;

                var broker = ResolveBrokerName(TradingManager);
                var tickSize = ResolveTickSize();
                var digits = ResolvePriceDigits(tickSize);
                var fmt = "F" + Math.Clamp(digits, 0, 8).ToString(CultureInfo.InvariantCulture);

                int count = Math.Min(CurrentBar, Math.Clamp(MaxBarsToExport, 100, 5000));
                int startBar = Math.Max(0, CurrentBar - count);

                var sb = new StringBuilder(count * 48 + 256);
                sb.Append("{\n");
                sb.Append("  \"protocol\": \"").Append(BarsProtocol).Append("\",\n");
                sb.Append("  \"platform\": \"").Append(BridgePlatform).Append("\",\n");
                sb.Append("  \"broker\": \"").Append(JsonEscapeAscii(broker)).Append("\",\n");
                sb.Append("  \"exportedAt\": \"").Append(nowUtc.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture)).Append("\",\n");
                sb.Append("  \"series\": [\n");
                sb.Append("    {\n");
                sb.Append("      \"symbol\": \"").Append(JsonEscapeAscii(symbol)).Append("\",\n");
                sb.Append("      \"timeframe\": \"").Append(JsonEscapeAscii(tf)).Append("\",\n");
                sb.Append("      \"digits\": ").Append(digits.ToString(CultureInfo.InvariantCulture)).Append(",\n");
                sb.Append("      \"bars\": [");

                bool first = true;
                for (int i = startBar; i < CurrentBar; i++)
                {
                    var c = GetCandle(i);
                    if (c == null || c.Close <= 0) continue;
                    var utc = c.Time.Kind == DateTimeKind.Utc ? c.Time : DateTime.SpecifyKind(c.Time, DateTimeKind.Utc);
                    var epoch = new DateTimeOffset(utc).ToUnixTimeSeconds();
                    if (!first) sb.Append(',');
                    first = false;
                    sb.Append('[').Append(epoch.ToString(CultureInfo.InvariantCulture))
                      .Append(',').Append(FormatSafeDouble((double)c.Open, fmt))
                      .Append(',').Append(FormatSafeDouble((double)c.High, fmt))
                      .Append(',').Append(FormatSafeDouble((double)c.Low, fmt))
                      .Append(',').Append(FormatSafeDouble((double)c.Close, fmt))
                      .Append(']');
                }

                sb.Append("]\n    }\n  ]\n}\n");

                EnsureDirectories();
                var safeKey = SanitizeFileToken(symbol + "_" + tf);
                var tmpPath = Path.Combine(_cacheDir, "bars_atas_" + safeKey + ".json.tmp");
                var targetPath = Path.Combine(_barsDir, "bars_atas_" + safeKey + ".json");
                File.WriteAllText(tmpPath, sb.ToString(), new UTF8Encoding(false));
                AtomicReplaceFile(tmpPath, targetPath);

                _lastBarsExportUtc = nowUtc;
                _lastExportedBarCount = CurrentBar;
            }
            catch
            {
                // Ignore transient bar write error
            }
        }

        // ====================================================================
        // Resilient ATAS 8.x Metadata & Reflection Helpers (0-Break across 8.0.x)
        // ====================================================================

        private FillItem? ExtractFill(MyTrade trade, string fallbackSymbol, string fallbackAccount)
        {
            try
            {
                var vol = ReadDecimalProp(trade, "Volume", "Quantity", "Size");
                var price = ReadDecimalProp(trade, "Price", "ExecutionPrice");
                if (vol <= 0 || price <= 0) return null;

                var dirStr = ReadStringProp(trade, "OrderDirection", "Direction", "Side");
                var isBuy = dirStr.IndexOf("Buy", StringComparison.OrdinalIgnoreCase) >= 0
                            || dirStr.IndexOf("Long", StringComparison.OrdinalIgnoreCase) >= 0;

                var time = ReadDateTimeProp(trade, "Time", "ExecutionTime");
                if (time == DateTime.MinValue) time = DateTime.UtcNow;
                var timeUtc = time.Kind == DateTimeKind.Utc ? time : DateTime.SpecifyKind(time, DateTimeKind.Utc);

                var id = ReadStringProp(trade, "Id", "TradeId", "ExecutionId");
                if (string.IsNullOrWhiteSpace(id))
                    id = $"{timeUtc.Ticks}_{price:0.####}_{vol:0.####}";

                var orderId = ReadStringProp(trade, "OrderId");
                var acct = ReadStringProp(trade, "AccountID", "AccountId");
                if (string.IsNullOrWhiteSpace(acct)) acct = fallbackAccount;

                var sym = ReadStringProp(trade, "SecurityId");
                if (string.IsNullOrWhiteSpace(sym))
                {
                    var secObj = ReadObjProp(trade, "Security");
                    sym = secObj != null ? ReadStringProp(secObj, "Code", "SecurityId", "Name") : "";
                }
                if (string.IsNullOrWhiteSpace(sym)) sym = fallbackSymbol;

                var comm = Math.Abs(ReadDecimalProp(trade, "Commission", "BrokerCommission"));
                var comment = "";
                var orderObj = ReadObjProp(trade, "Order");
                if (orderObj != null)
                    comment = ReadStringProp(orderObj, "Comment", "Tag", "Name");

                return new FillItem
                {
                    Id = id,
                    OrderId = orderId,
                    Symbol = sym,
                    AccountId = acct,
                    IsBuy = isBuy,
                    Volume = vol,
                    Price = price,
                    Commission = comm,
                    TimeUtc = timeUtc,
                    Comment = comment
                };
            }
            catch
            {
                return null;
            }
        }

        private string ResolveSymbol(ITradingManager? tm)
        {
            var s = InstrumentInfo != null ? ReadStringProp(InstrumentInfo, "Instrument", "Code", "Name") : "";
            if (!string.IsNullOrWhiteSpace(s)) return s.Trim();
            if (tm?.Security != null)
            {
                s = ReadStringProp(tm.Security, "Code", "SecurityId", "Name");
                if (!string.IsNullOrWhiteSpace(s)) return s.Trim();
            }
            return "UNKNOWN";
        }

        private string ResolveAccountId(ITradingManager? tm)
        {
            if (tm?.Portfolio != null)
            {
                var id = ReadStringProp(tm.Portfolio, "AccountID", "AccountId", "AccountName", "Name");
                if (!string.IsNullOrWhiteSpace(id)) return id.Trim();
            }
            return "ATAS_DEFAULT";
        }

        private string ResolveBrokerName(ITradingManager? tm)
        {
            var ex = InstrumentInfo != null ? ReadStringProp(InstrumentInfo, "Exchange") : "";
            if (!string.IsNullOrWhiteSpace(ex)) return "ATAS / " + ex.Trim();
            if (tm?.Portfolio != null)
            {
                var conn = ReadStringProp(tm.Portfolio, "ConnectorName", "ProviderName", "Broker");
                if (!string.IsNullOrWhiteSpace(conn)) return "ATAS / " + conn.Trim();
            }
            return "ATAS 8";
        }

        private static bool DetectIsDemoAccount(string accountId, string broker, object? portfolio)
        {
            if (portfolio != null)
            {
                var isRealObj = ReadObjProp(portfolio, "IsRealAccount");
                if (isRealObj is bool isReal)
                    return !isReal;
            }
            var joined = (accountId + " " + broker + " " + (portfolio != null ? ReadStringProp(portfolio, "AccountKind", "DepoName", "Name", "AccountName") : "")).ToLowerInvariant();
            if (joined.Contains("sim") || joined.Contains("demo") || joined.Contains("replay") || joined.Contains("paper") || joined.Contains("test"))
                return true;
            return false;
        }

        private decimal ResolveTickSize()
        {
            if (InstrumentInfo != null)
            {
                var ts = ReadDecimalProp(InstrumentInfo, "TickSize", "OriginalTickSize");
                if (ts > 0) return ts;
            }
            if (TradingManager?.Security != null)
            {
                var ts = ReadDecimalProp(TradingManager.Security, "TickSize");
                if (ts > 0) return ts;
            }
            return 0.01m;
        }

        private decimal ResolveTickCost(ITradingManager? tm)
        {
            if (tm?.Security != null)
            {
                var tc = ReadDecimalProp(tm.Security, "TickCost", "PointValue", "StepPrice");
                if (tc > 0) return tc;
            }
            if (InstrumentInfo != null)
            {
                var tc = ReadDecimalProp(InstrumentInfo, "TickCost", "PointValue");
                if (tc > 0) return tc;
            }
            return 0m;
        }

        private static int ResolvePriceDigits(decimal tickSize, ITradingManager? tm = null)
        {
            if (tm?.Security != null)
            {
                var d = (int)ReadDecimalProp(tm.Security, "Digits");
                if (d >= 0 && d <= 8 && ReadObjProp(tm.Security, "Digits") != null)
                    return d;
            }
            if (tickSize <= 0) return 2;
            var s = tickSize.ToString("0.########", CultureInfo.InvariantCulture);
            var idx = s.IndexOf('.');
            return idx < 0 ? 0 : Math.Clamp(s.Length - idx - 1, 0, 8);
        }

        private string ResolveNormalizedTimeframe()
        {
            var raw = ChartInfo != null ? ReadStringProp(ChartInfo, "TimeFrame") : "";
            if (string.IsNullOrWhiteSpace(raw)) return "M5";
            var up = raw.Trim().ToUpperInvariant();
            if (up == "1" || up == "M1" || up == "1M" || up == "1MIN") return "M1";
            if (up == "5" || up == "M5" || up == "5M" || up == "5MIN") return "M5";
            if (up == "15" || up == "M15" || up == "15M" || up == "15MIN") return "M15";
            if (up == "30" || up == "M30" || up == "30M" || up == "30MIN") return "M30";
            if (up == "60" || up == "H1" || up == "1H" || up == "60M" || up == "HOURLY") return "H1";
            if (up == "240" || up == "H4" || up == "4H" || up == "240M") return "H4";
            if (up == "D" || up == "D1" || up == "1D" || up == "DAILY") return "D1";
            if (up == "W" || up == "W1" || up == "1W" || up == "WEEKLY") return "W1";
            return up;
        }

        private static object? ReadObjProp(object target, params string[] names)
        {
            var t = target.GetType();
            foreach (var name in names)
            {
                var p = t.GetProperty(name, BindingFlags.Public | BindingFlags.Instance | BindingFlags.IgnoreCase);
                if (p == null) continue;
                try
                {
                    var v = p.GetValue(target);
                    if (v != null) return v;
                }
                catch { }
            }
            return null;
        }

        private static string ReadStringProp(object target, params string[] names)
        {
            var v = ReadObjProp(target, names);
            return v?.ToString()?.Trim() ?? "";
        }

        private static decimal ReadDecimalProp(object target, params string[] names)
        {
            var v = ReadObjProp(target, names);
            if (v == null) return 0m;
            if (v is decimal dm) return dm;
            if (v is double db) return double.IsNaN(db) || double.IsInfinity(db) ? 0m : (decimal)db;
            if (v is float fl) return float.IsNaN(fl) || float.IsInfinity(fl) ? 0m : (decimal)fl;
            if (v is int i) return i;
            if (v is long l) return l;
            return decimal.TryParse(v.ToString(), NumberStyles.Any, CultureInfo.InvariantCulture, out var parsed) ? parsed : 0m;
        }

        private static DateTime ReadDateTimeProp(object target, params string[] names)
        {
            var v = ReadObjProp(target, names);
            if (v is DateTime dt) return dt;
            if (v is DateTimeOffset dto) return dto.UtcDateTime;
            return DateTime.MinValue;
        }

        private void EnsureDirectories()
        {
            try
            {
                Directory.CreateDirectory(_ordersDir);
                Directory.CreateDirectory(_quotesDir);
                Directory.CreateDirectory(_barsDir);
                Directory.CreateDirectory(_cacheDir);
            }
            catch { }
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
                File.Copy(tmpPath, targetPath, overwrite: true);
                try { File.Delete(tmpPath); } catch { }
            }
        }

        private static string SanitizeFileToken(string raw)
        {
            var sb = new StringBuilder(raw.Length);
            foreach (var ch in raw)
                sb.Append(char.IsLetterOrDigit(ch) || ch == '_' || ch == '-' ? ch : '_');
            var s = sb.ToString().Trim('_');
            return string.IsNullOrEmpty(s) ? "default" : s;
        }

        private static string SanitizeToken(string raw) => SanitizeFileToken(raw);

        private static string FormatSafeDouble(double v, string fmt) =>
            double.IsNaN(v) || double.IsInfinity(v) ? "0" : v.ToString(fmt, CultureInfo.InvariantCulture);

        // Pure 7-bit ASCII JSON escaping (zero cp1252/GBK mojibake on any Windows locale)
        private static string JsonEscapeAscii(string? raw)
        {
            if (string.IsNullOrEmpty(raw)) return "";
            var sb = new StringBuilder(raw.Length + 8);
            foreach (var ch in raw)
            {
                switch (ch)
                {
                    case '"': sb.Append("\\\""); break;
                    case '\\': sb.Append("\\\\"); break;
                    case '\n': sb.Append("\\n"); break;
                    case '\r': sb.Append("\\r"); break;
                    case '\t': sb.Append("\\t"); break;
                    default:
                        if (ch < 32 || ch > 126)
                            sb.Append("\\u").Append(((int)ch).ToString("x4", CultureInfo.InvariantCulture));
                        else
                            sb.Append(ch);
                        break;
                }
            }
            return sb.ToString();
        }
    }
}
