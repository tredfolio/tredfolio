// ============================================================================
// TradingNotes_NinjaTraderBridge.cs
// TradingNotes Official Read-Only Order Sync Bridge for NinjaTrader 8 (Indicator)
// 100% 只读订单同步桥接指标 — 零下单权限 / 零网络请求 / 仅写本地 JSON 文件
//
// 【安全承诺 / Security Guarantee】
// 1. 本指标继承 NinjaTrader.NinjaScript.Indicators.Indicator（纯只读观测层），
//    绝不调用任何 SubmitOrder / EnterLong / EnterShort / ExitLong / ExitShort /
//    CancelOrder / ChangeOrder 等交易指令。
// 2. 零网络外联，绝不读取或传输登录密码、API 密钥或资金密码。
// 3. 仅监听 Account.ExecutionUpdate / Account.PositionUpdate 及图表只读行情，按协议原子写入本地目录：
//    %LOCALAPPDATA%\TradingNotes\BridgeInbox\orders\orders_nt8_<AccountName>.json
//    %LOCALAPPDATA%\TradingNotes\BridgeInbox\quotes\quotes_nt8_<AccountName>.json
//
// 【安装方法 / Quick Install】
// 1. 将本文件复制到：Documents\NinjaTrader 8\bin\Custom\Indicators\
// 2. 在 NinjaTrader 8 中打开「New -> NinjaScript Editor」，按 F5 编译
// 3. 在任意图表右键「Indicators...」添加 TradingNotes_NinjaTraderBridge 即可
// ============================================================================

#region Using declarations
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.ComponentModel.DataAnnotations;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading;
using NinjaTrader.Cbi;
using NinjaTrader.Data;
using NinjaTrader.NinjaScript;
#endregion

namespace NinjaTrader.NinjaScript.Indicators
{
    public class TradingNotes_NinjaTraderBridge : Indicator
    {
        private const string BridgeProtocol = "TradingNotes.OrderBridge.v1";
        private const string QuoteProtocol = "TradingNotes.QuoteFeed.v1";
        private const string BridgePlatform = "NinjaTrader 8";

        private static readonly object _quoteFileLock = new object();
        private static readonly Dictionary<string, QuoteSnapshot> _sharedQuotes = new Dictionary<string, QuoteSnapshot>(StringComparer.OrdinalIgnoreCase);

        private readonly object _syncLock = new object();
        private readonly List<Account> _subscribedAccounts = new List<Account>();
        private readonly HashSet<string> _dirtyAccounts = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<string, double> _entrySpreadTicksByExecId = new Dictionary<string, double>(StringComparer.OrdinalIgnoreCase);

        private Timer _debounceTimer;
        private string _ordersDir = string.Empty;
        private string _quotesDir = string.Empty;
        private string _cacheDir = string.Empty;
        private double _liveBid;
        private double _liveAsk;
        private double _liveHigh;
        private double _liveLow;
        private int _liveMinuteKey = -1;
        private DateTime _lastQuoteExportUtc = DateTime.MinValue;

        #region Properties

        [NinjaScriptProperty]
        [Display(Name = "监听账户过滤 (留空=全部账户)", Description = "指定单个账户名（如 Sim101），留空则自动监听所有已连接账户", Order = 1, GroupName = "TradingNotes Bridge")]
        public string AccountFilter { get; set; }

        [NinjaScriptProperty]
        [Range(1, 3650)]
        [Display(Name = "同步历史天数 (History Days)", Description = "导出最近 N 天内的已平仓成交回合", Order = 2, GroupName = "TradingNotes Bridge")]
        public int HistoryDays { get; set; }

        [NinjaScriptProperty]
        [Display(Name = "同时导出当前持仓 (Include Open Positions)", Description = "是否同步导出当前仍在持有的未平仓合约", Order = 3, GroupName = "TradingNotes Bridge")]
        public bool IncludeOpenPositions { get; set; }

        [NinjaScriptProperty]
        [Range(200, 30000)]
        [Display(Name = "合并写盘防抖毫秒 (Debounce Ms)", Description = "高频连续成交时的合并写盘延迟，避免频繁读写磁盘", Order = 4, GroupName = "TradingNotes Bridge")]
        public int DebounceMs { get; set; }

        [NinjaScriptProperty]
        [Display(Name = "导出实时盘面报价 (Export Live Quotes)", Description = "按 TradingNotes.QuoteFeed.v1 导出当前图表品种 Bid/Ask/High/Low 供虚空做单自动判定止盈止损", Order = 5, GroupName = "TradingNotes Bridge")]
        public bool ExportQuotes { get; set; }

        [NinjaScriptProperty]
        [Range(1, 60)]
        [Display(Name = "报价节流间隔秒数 (Quote Interval Sec)", Description = "实时盘面报价写盘节流间隔（推荐 2~3 秒）", Order = 6, GroupName = "TradingNotes Bridge")]
        public int QuoteIntervalSec { get; set; }

        #endregion

        private sealed class QuoteSnapshot
        {
            public string Symbol;
            public string Broker;
            public double Bid;
            public double Ask;
            public double High;
            public double Low;
            public int SpreadPoints;
            public int Digits;
            public DateTime UpdatedLocal;
        }

        private sealed class OpenLot
        {
            public bool IsLong;
            public int RemainingQty;
            public double EntryPrice;
            public DateTime EntryTime;
            public double CommissionPerUnit;
            public string EntryExecutionId;
            public string OrderName;
            public bool IsAutomated;
            public double? EntrySpreadTicks;
        }

        private sealed class BridgeOrderRecord
        {
            public string TicketId;
            public string Symbol;
            public string Broker;
            public bool IsClosed;
            public bool IsLong;
            public double Lots;
            public double EntryPrice;
            public double? ExitPrice;
            public double? SpreadPoints;
            public string SpreadSource;
            public double? PnlPoints;
            public double? RealizedPnl;
            public DateTime EntryAt;
            public DateTime? ExitAt;
            public string ExecutionMode;
            public string Comment;
            public int Digits;
        }

        protected override void OnStateChange()
        {
            if (State == State.SetDefaults)
            {
                Name = "TradingNotes_NinjaTraderBridge";
                Description = "TradingNotes 官方只读订单与实时报价桥接指标 (NinjaTrader 8) — 绝对只读，绝不下单。";
                Calculate = Calculate.OnBarClose;
                IsOverlay = true;
                DisplayInDataBox = false;
                DrawOnPricePanel = false;
                DrawHorizontalGridLines = false;
                DrawVerticalGridLines = false;
                PaintPriceMarkers = false;
                ScaleJustification = NinjaTrader.Gui.Chart.ScaleJustification.Right;
                IsSuspendedWhileInactive = false;

                AccountFilter = string.Empty;
                HistoryDays = 30;
                IncludeOpenPositions = true;
                DebounceMs = 800;
                ExportQuotes = true;
                QuoteIntervalSec = 2;
            }
            else if (State == State.DataLoaded)
            {
                InitializeDirectories();
                _debounceTimer = new Timer(OnDebounceTimerElapsed, null, Timeout.Infinite, Timeout.Infinite);
                SubscribeAccounts();
                ExportAllSubscribedAccounts();
            }
            else if (State == State.Terminated)
            {
                UnsubscribeAccounts();

                if (_debounceTimer != null)
                {
                    try { _debounceTimer.Dispose(); } catch { }
                    _debounceTimer = null;
                }
            }
        }

        protected override void OnBarUpdate()
        {
            // 纯只读行情快照：仅在实时状态节流导出当前图表品种 Bid/Ask/High[0]/Low[0]
            if (!ExportQuotes || State != State.Realtime || CurrentBar < 0 || Instrument == null)
                return;

            TryExportChartQuoteThrottled(false);
        }

        protected override void OnMarketData(MarketDataEventArgs marketDataUpdate)
        {
            if (!ExportQuotes || State != State.Realtime || marketDataUpdate == null || Instrument == null)
                return;

            double price = marketDataUpdate.Price;
            if (price > 0 && !double.IsNaN(price) && !double.IsInfinity(price))
            {
                if (marketDataUpdate.MarketDataType == MarketDataType.Bid)
                    _liveBid = price;
                else if (marketDataUpdate.MarketDataType == MarketDataType.Ask)
                    _liveAsk = price;

                int minuteKey = DateTime.Now.Year * 1000000 + DateTime.Now.DayOfYear * 1440 + DateTime.Now.Hour * 60 + DateTime.Now.Minute;
                if (minuteKey != _liveMinuteKey)
                {
                    _liveMinuteKey = minuteKey;
                    _liveHigh = price;
                    _liveLow = price;
                }
                else
                {
                    if (_liveHigh <= 0 || price > _liveHigh)
                        _liveHigh = price;
                    if (_liveLow <= 0 || price < _liveLow)
                        _liveLow = price;
                }
            }

            TryExportChartQuoteThrottled(false);
        }

        // ====================================================================
        // 账户事件订阅与只读监听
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

        private void SubscribeAccounts()
        {
            lock (_syncLock)
            {
                UnsubscribeAccountsNoLock();

                string filter = string.IsNullOrWhiteSpace(AccountFilter) ? string.Empty : AccountFilter.Trim();
                lock (Account.All)
                {
                    foreach (Account acct in Account.All)
                    {
                        if (acct == null)
                            continue;
                        if (filter.Length > 0 && !string.Equals(acct.Name, filter, StringComparison.OrdinalIgnoreCase))
                            continue;

                        acct.ExecutionUpdate += OnAccountExecutionUpdate;
                        acct.PositionUpdate += OnAccountPositionUpdate;
                        _subscribedAccounts.Add(acct);
                    }
                }
            }

            Print(string.Format(CultureInfo.InvariantCulture,
                "TradingNotes 只读桥接指标 (NinjaTrader 8) 已启动 | 监听账户数: {0} | 输出目录: {1}",
                _subscribedAccounts.Count, _ordersDir));
        }

        private void UnsubscribeAccounts()
        {
            lock (_syncLock)
            {
                UnsubscribeAccountsNoLock();
            }
        }

        private void UnsubscribeAccountsNoLock()
        {
            foreach (Account acct in _subscribedAccounts)
            {
                if (acct == null)
                    continue;
                try
                {
                    acct.ExecutionUpdate -= OnAccountExecutionUpdate;
                    acct.PositionUpdate -= OnAccountPositionUpdate;
                }
                catch
                {
                    // Ignore teardown errors
                }
            }
            _subscribedAccounts.Clear();
        }

        private void OnAccountExecutionUpdate(object sender, ExecutionEventArgs e)
        {
            if (e == null || e.Execution == null || e.Execution.Account == null)
                return;

            Account acct = e.Execution.Account;
            CaptureSpreadForExecution(e.Execution);
            ScheduleAccountExport(acct.Name);
        }

        private void OnAccountPositionUpdate(object sender, PositionEventArgs e)
        {
            if (e == null || e.Position == null || e.Position.Account == null)
                return;

            ScheduleAccountExport(e.Position.Account.Name);
        }

        private void CaptureSpreadForExecution(Execution exec)
        {
            if (exec == null || string.IsNullOrWhiteSpace(exec.ExecutionId) || exec.Instrument == null)
                return;

            try
            {
                // 若成交品种与当前图表品种一致，顺手锁存开仓瞬间买卖价差（单位：Ticks）
                if (Instrument != null &&
                    string.Equals(Instrument.FullName, exec.Instrument.FullName, StringComparison.OrdinalIgnoreCase))
                {
                    double ask = GetCurrentAsk();
                    double bid = GetCurrentBid();
                    double tickSize = exec.Instrument.MasterInstrument.TickSize;
                    if (ask > 0 && bid > 0 && ask >= bid && tickSize > 0)
                    {
                        double spreadTicks = Math.Round((ask - bid) / tickSize, 1, MidpointRounding.AwayFromZero);
                        lock (_syncLock)
                        {
                            _entrySpreadTicksByExecId[exec.ExecutionId] = spreadTicks;
                        }
                    }
                }
            }
            catch
            {
                // Ignore market data unavailability outside live chart feed
            }
        }

        private void ScheduleAccountExport(string accountName)
        {
            if (string.IsNullOrWhiteSpace(accountName))
                return;

            lock (_syncLock)
            {
                _dirtyAccounts.Add(accountName);
                if (_debounceTimer != null)
                {
                    int delay = Math.Max(200, DebounceMs);
                    _debounceTimer.Change(delay, Timeout.Infinite);
                }
            }
        }

        private void OnDebounceTimerElapsed(object state)
        {
            List<Account> targets = new List<Account>();
            lock (_syncLock)
            {
                if (_dirtyAccounts.Count == 0)
                    return;

                foreach (Account acct in _subscribedAccounts)
                {
                    if (acct != null && _dirtyAccounts.Contains(acct.Name))
                        targets.Add(acct);
                }
                _dirtyAccounts.Clear();
            }

            foreach (Account acct in targets)
            {
                ExportAccountOrders(acct);
            }
        }

        private void ExportAllSubscribedAccounts()
        {
            List<Account> snapshot;
            lock (_syncLock)
            {
                snapshot = new List<Account>(_subscribedAccounts);
            }

            foreach (Account acct in snapshot)
            {
                ExportAccountOrders(acct);
            }
        }

        // ====================================================================
        // FIFO 回合匹配与 TradingNotes.OrderBridge.v1 原子写入
        // ====================================================================

        private void ExportAccountOrders(Account account)
        {
            if (account == null)
                return;

            try
            {
                Directory.CreateDirectory(_ordersDir);
                Directory.CreateDirectory(_cacheDir);

                string brokerName = ResolveBrokerName(account);
                DateTime cutoff = DateTime.Now.AddDays(-Math.Max(1, HistoryDays));
                var records = new List<BridgeOrderRecord>();

                // 1. 按时间顺序读取成交并通过 FIFO 队列还原完整已平仓回合
                List<Execution> executions;
                lock (account.Executions)
                {
                    executions = account.Executions
                        .Where(ex => ex != null && ex.Instrument != null && ex.Quantity > 0 && ex.Price > 0)
                        .OrderBy(ex => ex.Time)
                        .ThenBy(ex => ex.ExecutionId, StringComparer.Ordinal)
                        .ToList();
                }

                var openQueuesByInstrument = new Dictionary<string, Queue<OpenLot>>(StringComparer.OrdinalIgnoreCase);

                foreach (Execution exec in executions)
                {
                    bool isBuyFill = IsBuyExecution(exec);
                    string instKey = exec.Instrument.FullName ?? exec.Instrument.MasterInstrument.Name;
                    if (string.IsNullOrWhiteSpace(instKey))
                        continue;

                    Queue<OpenLot> queue;
                    if (!openQueuesByInstrument.TryGetValue(instKey, out queue))
                    {
                        queue = new Queue<OpenLot>();
                        openQueuesByInstrument[instKey] = queue;
                    }

                    int remaining = exec.Quantity;
                    double commPerUnit = exec.Quantity > 0 ? Math.Abs(exec.Commission) / exec.Quantity : 0.0;
                    double tickSize = exec.Instrument.MasterInstrument.TickSize > 0 ? exec.Instrument.MasterInstrument.TickSize : 0.01;
                    double pointValue = exec.Instrument.MasterInstrument.PointValue > 0 ? exec.Instrument.MasterInstrument.PointValue : 1.0;
                    int digits = CountDecimalPlaces(tickSize);
                    bool isAutoExec = IsAutomatedExecution(exec);
                    string orderLabel = exec.Order != null ? (exec.Order.Name ?? string.Empty) : string.Empty;

                    // 若当前队列存在反方向未平仓批次，按 FIFO 逐笔撮合平仓回合
                    int sliceIndex = 0;
                    while (remaining > 0 && queue.Count > 0 && queue.Peek().IsLong != isBuyFill)
                    {
                        OpenLot openLot = queue.Peek();
                        int matchedQty = Math.Min(remaining, openLot.RemainingQty);
                        double priceDiff = openLot.IsLong
                            ? (exec.Price - openLot.EntryPrice)
                            : (openLot.EntryPrice - exec.Price);

                        double pnlTicks = Math.Round(priceDiff / tickSize, 1, MidpointRounding.AwayFromZero);
                        double totalComm = (openLot.CommissionPerUnit + commPerUnit) * matchedQty;
                        double realizedPnl = Math.Round(priceDiff * pointValue * matchedQty - totalComm, 2, MidpointRounding.AwayFromZero);

                        if (exec.Time >= cutoff)
                        {
                            sliceIndex++;
                            string baseExecId = string.IsNullOrWhiteSpace(exec.ExecutionId)
                                ? exec.Time.Ticks.ToString(CultureInfo.InvariantCulture)
                                : exec.ExecutionId;
                            string ticketId = sliceIndex == 1
                                ? "NT8-" + baseExecId
                                : "NT8-" + baseExecId + "-" + sliceIndex.ToString(CultureInfo.InvariantCulture);

                            string comment = BuildTradeComment(openLot.OrderName, orderLabel);

                            records.Add(new BridgeOrderRecord
                            {
                                TicketId = ticketId,
                                Symbol = instKey,
                                Broker = brokerName,
                                IsClosed = true,
                                IsLong = openLot.IsLong,
                                Lots = matchedQty,
                                EntryPrice = openLot.EntryPrice,
                                ExitPrice = exec.Price,
                                SpreadPoints = openLot.EntrySpreadTicks,
                                SpreadSource = openLot.EntrySpreadTicks.HasValue ? "captured" : "unavailable",
                                PnlPoints = pnlTicks,
                                RealizedPnl = realizedPnl,
                                EntryAt = openLot.EntryTime,
                                ExitAt = exec.Time,
                                ExecutionMode = (openLot.IsAutomated || isAutoExec) ? "ea" : "manual",
                                Comment = comment,
                                Digits = digits
                            });
                        }

                        openLot.RemainingQty -= matchedQty;
                        remaining -= matchedQty;
                        if (openLot.RemainingQty <= 0)
                            queue.Dequeue();
                    }

                    // 剩余手数记为新的开仓批次入队
                    if (remaining > 0)
                    {
                        double? capturedSpread = null;
                        if (!string.IsNullOrWhiteSpace(exec.ExecutionId))
                        {
                            lock (_syncLock)
                            {
                                double sp;
                                if (_entrySpreadTicksByExecId.TryGetValue(exec.ExecutionId, out sp))
                                    capturedSpread = sp;
                            }
                        }

                        queue.Enqueue(new OpenLot
                        {
                            IsLong = isBuyFill,
                            RemainingQty = remaining,
                            EntryPrice = exec.Price,
                            EntryTime = exec.Time,
                            CommissionPerUnit = commPerUnit,
                            EntryExecutionId = exec.ExecutionId ?? string.Empty,
                            OrderName = orderLabel,
                            IsAutomated = isAutoExec,
                            EntrySpreadTicks = capturedSpread
                        });
                    }
                }

                // 按平仓时间倒序排列已平仓回合
                records.Reverse();

                // 2. 导出当前未平仓持仓
                if (IncludeOpenPositions)
                {
                    List<Position> openPositions;
                    lock (account.Positions)
                    {
                        openPositions = account.Positions
                            .Where(p => p != null && p.Instrument != null && p.MarketPosition != MarketPosition.Flat && p.Quantity > 0)
                            .ToList();
                    }

                    foreach (Position pos in openPositions)
                    {
                        string instKey = pos.Instrument.FullName ?? pos.Instrument.MasterInstrument.Name;
                        double tickSize = pos.Instrument.MasterInstrument.TickSize > 0 ? pos.Instrument.MasterInstrument.TickSize : 0.01;
                        int digits = CountDecimalPlaces(tickSize);
                        bool isLong = pos.MarketPosition == MarketPosition.Long;

                        DateTime openTime = DateTime.Now;
                        double? openSpread = null;
                        string openMode = "manual";
                        Queue<OpenLot> queue;
                        if (openQueuesByInstrument.TryGetValue(instKey, out queue) && queue.Count > 0)
                        {
                            OpenLot firstLot = queue.Peek();
                            openTime = firstLot.EntryTime;
                            openSpread = firstLot.EntrySpreadTicks;
                            openMode = firstLot.IsAutomated ? "ea" : "manual";
                        }

                        double? unrealizedPnl = null;
                        try
                        {
                            double u = pos.GetUnrealizedProfitLoss(PerformanceUnit.Currency);
                            if (!double.IsNaN(u) && !double.IsInfinity(u))
                                unrealizedPnl = Math.Round(u, 2, MidpointRounding.AwayFromZero);
                        }
                        catch
                        {
                            // Market price may not yet be populated for non-chart instruments
                        }

                        records.Add(new BridgeOrderRecord
                        {
                            TicketId = "NT8-OPEN-" + SanitizeFileToken(account.Name) + "-" + SanitizeFileToken(instKey),
                            Symbol = instKey,
                            Broker = brokerName,
                            IsClosed = false,
                            IsLong = isLong,
                            Lots = pos.Quantity,
                            EntryPrice = pos.AveragePrice,
                            ExitPrice = null,
                            SpreadPoints = openSpread,
                            SpreadSource = openSpread.HasValue ? "captured" : "unavailable",
                            PnlPoints = null,
                            RealizedPnl = unrealizedPnl,
                            EntryAt = openTime,
                            ExitAt = null,
                            ExecutionMode = openMode,
                            Comment = "持仓中",
                            Digits = digits
                        });
                    }
                }

                // 3. 构造标准 TradingNotes.OrderBridge.v1 JSON 并原子替换
                string safeAcct = SanitizeFileToken(account.Name);
                string tmpPath = Path.Combine(_cacheDir, "orders_nt8_" + safeAcct + ".json.tmp");
                string targetPath = Path.Combine(_ordersDir, "orders_nt8_" + safeAcct + ".json");

                string json = SerializeBridgeSnapshot(brokerName, account.Name, records);
                File.WriteAllText(tmpPath, json, new UTF8Encoding(false));
                AtomicReplaceFile(tmpPath, targetPath);
            }
            catch (Exception ex)
            {
                Print("TradingNotes NinjaTrader 8 同步写入异常: " + ex.Message);
            }
        }

        private static string SerializeBridgeSnapshot(string broker, string accountName, List<BridgeOrderRecord> orders)
        {
            var sb = new StringBuilder(4096);
            sb.Append("{\n");
            sb.Append("  \"protocol\": \"").Append(BridgeProtocol).Append("\",\n");
            sb.Append("  \"platform\": \"").Append(BridgePlatform).Append("\",\n");
            bool isDemoAcct = !string.IsNullOrWhiteSpace(accountName) && (
                accountName.IndexOf("sim", StringComparison.OrdinalIgnoreCase) >= 0 ||
                accountName.IndexOf("demo", StringComparison.OrdinalIgnoreCase) >= 0 ||
                accountName.IndexOf("replay", StringComparison.OrdinalIgnoreCase) >= 0 ||
                accountName.IndexOf("paper", StringComparison.OrdinalIgnoreCase) >= 0);

            sb.Append("  \"broker\": \"").Append(JsonEscape(broker)).Append("\",\n");
            sb.Append("  \"account\": \"").Append(JsonEscape(accountName)).Append("\",\n");
            sb.Append("  \"isDemo\": ").Append(isDemoAcct ? "true" : "false").Append(",\n");
            sb.Append("  \"exportedAt\": \"").Append(DateTime.Now.ToString("yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture)).Append("\",\n");
            sb.Append("  \"orders\": [\n");

            for (int i = 0; i < orders.Count; i++)
            {
                BridgeOrderRecord rec = orders[i];
                string priceFmt = "F" + Math.Max(0, Math.Min(8, rec.Digits)).ToString(CultureInfo.InvariantCulture);

                if (i > 0)
                    sb.Append(",\n");

                sb.Append("    {\n");
                sb.Append("      \"ticketId\": \"").Append(JsonEscape(rec.TicketId)).Append("\",\n");
                sb.Append("      \"symbol\": \"").Append(JsonEscape(rec.Symbol)).Append("\",\n");
                sb.Append("      \"broker\": \"").Append(JsonEscape(rec.Broker)).Append("\",\n");
                sb.Append("      \"platform\": \"").Append(BridgePlatform).Append("\",\n");
                sb.Append("      \"isDemo\": ").Append(isDemoAcct ? "true" : "false").Append(",\n");
                sb.Append("      \"status\": \"").Append(rec.IsClosed ? "closed" : "open").Append("\",\n");
                sb.Append("      \"direction\": \"").Append(rec.IsLong ? "BUY" : "SELL").Append("\",\n");
                sb.Append("      \"lots\": ").Append(rec.Lots.ToString("0.####", CultureInfo.InvariantCulture)).Append(",\n");
                sb.Append("      \"entryPrice\": ").Append(FormatSafeDouble(rec.EntryPrice, priceFmt)).Append(",\n");
                sb.Append("      \"exitPrice\": ").Append(rec.ExitPrice.HasValue ? FormatSafeDouble(rec.ExitPrice.Value, priceFmt) : "null").Append(",\n");
                sb.Append("      \"stopLoss\": 0,\n");
                sb.Append("      \"takeProfit\": 0,\n");
                sb.Append("      \"spreadPoints\": ").Append(rec.SpreadPoints.HasValue ? FormatSafeDouble(rec.SpreadPoints.Value, "0.#") : "null").Append(",\n");
                sb.Append("      \"spreadSource\": \"").Append(rec.SpreadSource).Append("\",\n");
                sb.Append("      \"pnlPoints\": ").Append(rec.PnlPoints.HasValue ? FormatSafeDouble(rec.PnlPoints.Value, "0.#") : "null").Append(",\n");
                sb.Append("      \"realizedPnl\": ").Append(rec.RealizedPnl.HasValue ? FormatSafeDouble(rec.RealizedPnl.Value, "0.00") : "null").Append(",\n");
                sb.Append("      \"entryAt\": \"").Append(rec.EntryAt.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture)).Append("\",\n");
                sb.Append("      \"exitAt\": \"").Append(rec.ExitAt.HasValue ? rec.ExitAt.Value.ToString("yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture) : string.Empty).Append("\",\n");
                sb.Append("      \"magicNumber\": 0,\n");
                sb.Append("      \"executionMode\": \"").Append(rec.ExecutionMode).Append("\",\n");
                sb.Append("      \"comment\": \"").Append(JsonEscape(rec.Comment)).Append("\"\n");
                sb.Append("    }");
            }

            sb.Append(orders.Count > 0 ? "\n  ]\n}\n" : "  ]\n}\n");
            return sb.ToString();
        }

        // ====================================================================
        // 实时盘面报价原子导出 (TradingNotes.QuoteFeed.v1)
        // ====================================================================

        private void TryExportChartQuoteThrottled(bool force)
        {
            if (!ExportQuotes || Instrument == null)
                return;

            DateTime nowUtc = DateTime.UtcNow;
            int minIntervalSec = Math.Max(1, QuoteIntervalSec);
            if (!force && (nowUtc - _lastQuoteExportUtc).TotalSeconds < minIntervalSec)
                return;

            try
            {
                string symbol = Instrument.FullName ?? Instrument.MasterInstrument.Name;
                if (string.IsNullOrWhiteSpace(symbol))
                    return;

                double bid = _liveBid;
                double ask = _liveAsk;
                try
                {
                    double curBid = GetCurrentBid();
                    double curAsk = GetCurrentAsk();
                    if (curBid > 0 && !double.IsNaN(curBid) && !double.IsInfinity(curBid))
                        bid = curBid;
                    if (curAsk > 0 && !double.IsNaN(curAsk) && !double.IsInfinity(curAsk))
                        ask = curAsk;
                }
                catch
                {
                    // Fallback to cached tick bid/ask
                }

                if ((bid <= 0 || ask <= 0) && CurrentBar >= 0)
                {
                    try
                    {
                        double lastClose = Close[0];
                        if (lastClose > 0 && !double.IsNaN(lastClose) && !double.IsInfinity(lastClose))
                        {
                            if (bid <= 0) bid = lastClose;
                            if (ask <= 0) ask = bid;
                        }
                    }
                    catch
                    {
                        // Ignore series access outside active bars
                    }
                }

                if (bid <= 0 || ask <= 0)
                    return;
                if (ask < bid)
                    ask = bid;

                double high = Math.Max(bid, ask);
                double low = Math.Min(bid, ask);
                try
                {
                    if (CurrentBar >= 0)
                    {
                        double barHigh = High[0];
                        double barLow = Low[0];
                        if (barHigh > 0 && !double.IsNaN(barHigh) && !double.IsInfinity(barHigh))
                            high = Math.Max(barHigh, bid);
                        if (barLow > 0 && !double.IsNaN(barLow) && !double.IsInfinity(barLow))
                            low = Math.Min(barLow, bid);
                    }
                }
                catch
                {
                    // Fallback to tick extremes
                }

                int curMinuteKey = DateTime.Now.Year * 1000000 + DateTime.Now.DayOfYear * 1440 + DateTime.Now.Hour * 60 + DateTime.Now.Minute;
                if (_liveMinuteKey == curMinuteKey)
                {
                    if (_liveHigh > 0 && _liveHigh > high)
                        high = _liveHigh;
                    if (_liveLow > 0 && _liveLow < low)
                        low = _liveLow;
                }

                double tickSize = Instrument.MasterInstrument.TickSize > 0 ? Instrument.MasterInstrument.TickSize : 0.01;
                int digits = CountDecimalPlaces(tickSize);
                int spreadPoints = (ask >= bid && tickSize > 0)
                    ? (int)Math.Round((ask - bid) / tickSize, MidpointRounding.AwayFromZero)
                    : 0;

                string accountName;
                string brokerName;
                ResolvePrimaryQuoteAccount(out accountName, out brokerName);

                var snap = new QuoteSnapshot
                {
                    Symbol = symbol,
                    Broker = brokerName,
                    Bid = bid,
                    Ask = ask,
                    High = high,
                    Low = low,
                    SpreadPoints = spreadPoints,
                    Digits = digits,
                    UpdatedLocal = DateTime.Now
                };

                WriteSharedQuotesAtomically(accountName, brokerName, snap);
                _lastQuoteExportUtc = nowUtc;
            }
            catch
            {
                // Non-critical quote write failure will retry on next throttled tick
            }
        }

        private void ResolvePrimaryQuoteAccount(out string accountName, out string brokerName)
        {
            accountName = "default";
            brokerName = "NinjaTrader 8";

            lock (_syncLock)
            {
                if (_subscribedAccounts.Count > 0 && _subscribedAccounts[0] != null)
                {
                    Account primary = _subscribedAccounts[0];
                    if (!string.IsNullOrWhiteSpace(primary.Name))
                        accountName = primary.Name.Trim();
                    brokerName = ResolveBrokerName(primary);
                }
                else if (!string.IsNullOrWhiteSpace(AccountFilter))
                {
                    accountName = AccountFilter.Trim();
                }
            }
        }

        private void WriteSharedQuotesAtomically(string accountName, string brokerName, QuoteSnapshot currentQuote)
        {
            string safeAcct = SanitizeFileToken(accountName);
            string tmpPath = Path.Combine(_cacheDir, "quotes_nt8_" + safeAcct + ".json.tmp");
            string targetPath = Path.Combine(_quotesDir, "quotes_nt8_" + safeAcct + ".json");

            lock (_quoteFileLock)
            {
                Directory.CreateDirectory(_quotesDir);
                Directory.CreateDirectory(_cacheDir);

                _sharedQuotes[currentQuote.Symbol] = currentQuote;

                // 清理超过 10 分钟未刷新的已关闭图表品种
                DateTime staleCutoff = DateTime.Now.AddMinutes(-10);
                var activeQuotes = new List<QuoteSnapshot>();
                var expiredKeys = new List<string>();
                foreach (var kv in _sharedQuotes)
                {
                    if (kv.Value == null || kv.Value.UpdatedLocal < staleCutoff)
                        expiredKeys.Add(kv.Key);
                    else
                        activeQuotes.Add(kv.Value);
                }
                foreach (string key in expiredKeys)
                    _sharedQuotes.Remove(key);

                string json = SerializeQuoteFeedSnapshot(brokerName, activeQuotes);
                File.WriteAllText(tmpPath, json, new UTF8Encoding(false));
                AtomicReplaceFile(tmpPath, targetPath);
            }
        }

        private static string SerializeQuoteFeedSnapshot(string broker, List<QuoteSnapshot> quotes)
        {
            string nowIso = DateTime.Now.ToString("yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture);
            var sb = new StringBuilder(1024);
            sb.Append("{\n");
            sb.Append("  \"protocol\": \"").Append(QuoteProtocol).Append("\",\n");
            sb.Append("  \"platform\": \"").Append(BridgePlatform).Append("\",\n");
            sb.Append("  \"broker\": \"").Append(JsonEscape(broker)).Append("\",\n");
            sb.Append("  \"exportedAt\": \"").Append(nowIso).Append("\",\n");
            sb.Append("  \"quotes\": [\n");

            for (int i = 0; i < quotes.Count; i++)
            {
                QuoteSnapshot q = quotes[i];
                string priceFmt = "F" + Math.Max(0, Math.Min(8, q.Digits)).ToString(CultureInfo.InvariantCulture);
                string updatedIso = q.UpdatedLocal.ToString("yyyy-MM-ddTHH:mm:ss", CultureInfo.InvariantCulture);

                if (i > 0)
                    sb.Append(",\n");

                sb.Append("    {\n");
                sb.Append("      \"symbol\": \"").Append(JsonEscape(q.Symbol)).Append("\",\n");
                sb.Append("      \"broker\": \"").Append(JsonEscape(q.Broker)).Append("\",\n");
                sb.Append("      \"platform\": \"").Append(BridgePlatform).Append("\",\n");
                sb.Append("      \"bid\": ").Append(FormatSafeDouble(q.Bid, priceFmt)).Append(",\n");
                sb.Append("      \"ask\": ").Append(FormatSafeDouble(q.Ask, priceFmt)).Append(",\n");
                sb.Append("      \"high\": ").Append(FormatSafeDouble(q.High, priceFmt)).Append(",\n");
                sb.Append("      \"low\": ").Append(FormatSafeDouble(q.Low, priceFmt)).Append(",\n");
                sb.Append("      \"spreadPoints\": ").Append(q.SpreadPoints.ToString(CultureInfo.InvariantCulture)).Append(",\n");
                sb.Append("      \"updatedAt\": \"").Append(updatedIso).Append("\"\n");
                sb.Append("    }");
            }

            sb.Append(quotes.Count > 0 ? "\n  ]\n}\n" : "  ]\n}\n");
            return sb.ToString();
        }

        // ====================================================================
        // 辅助方法
        // ====================================================================

        private static bool IsBuyExecution(Execution exec)
        {
            if (exec.Order != null)
            {
                return exec.Order.OrderAction == OrderAction.Buy ||
                       exec.Order.OrderAction == OrderAction.BuyToCover;
            }
            return exec.MarketPosition == MarketPosition.Long;
        }

        private static bool IsAutomatedExecution(Execution exec)
        {
            if (exec.IsEntryStrategy || exec.IsExitStrategy)
                return true;
            if (exec.Order != null && !string.IsNullOrWhiteSpace(exec.Order.FromEntrySignal))
                return true;
            return false;
        }

        private static string ResolveBrokerName(Account account)
        {
            try
            {
                if (account.Connection != null && account.Connection.Options != null &&
                    !string.IsNullOrWhiteSpace(account.Connection.Options.Name))
                {
                    return account.Connection.Options.Name.Trim();
                }
            }
            catch
            {
                // Fallback to account name
            }
            return string.IsNullOrWhiteSpace(account.Name) ? "NinjaTrader 8" : account.Name.Trim();
        }

        private static string BuildTradeComment(string entryOrderName, string exitOrderName)
        {
            string a = string.IsNullOrWhiteSpace(entryOrderName) ? string.Empty : entryOrderName.Trim();
            string b = string.IsNullOrWhiteSpace(exitOrderName) ? string.Empty : exitOrderName.Trim();
            if (a.Length > 0 && b.Length > 0 && !string.Equals(a, b, StringComparison.OrdinalIgnoreCase))
                return a + " -> " + b;
            return a.Length > 0 ? a : b;
        }

        private static int CountDecimalPlaces(double tickSize)
        {
            if (tickSize <= 0 || double.IsNaN(tickSize) || double.IsInfinity(tickSize))
                return 2;
            string s = tickSize.ToString("0.########", CultureInfo.InvariantCulture);
            int dot = s.IndexOf('.');
            return dot < 0 ? 0 : s.Length - dot - 1;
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
