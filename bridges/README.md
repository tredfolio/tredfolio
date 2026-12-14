# Tredfolio Open-Source Read-Only Broker Bridges

Every broker bridge shipped with Tredfolio is **100% open-source, auditable, and strictly read-only**.

## Security Audit Checklist

You can verify in under 60 seconds by inspecting [`mt4/Tredfolio_OrderBridge.mq4`](mt4/Tredfolio_OrderBridge.mq4):

1. **Zero Trade Execution**: Search the file for `OrderSend`, `OrderModify`, `OrderClose`, `OrderDelete`, or `WebRequest` — **none exist**.
2. **Zero Network Calls**: The bridge does not open sockets, does not make HTTP requests, and does not require MetaTrader's "Allow WebRequest" or "Allow DLL imports" checkboxes.
3. **Strictly Local Common File Export**: It writes only JSON snapshots of your account's orders, live quotes, and historical OHLC candles into MetaTrader's local `Common\Files\TradingNotes\` directory on your own machine.
4. **Build It Yourself**: If you prefer never running precompiled `.ex4` binaries, simply copy `mt4/Tredfolio_OrderBridge.mq4` into your MT4 `MQL4\Experts\` folder, open it in **MetaEditor**, review the code, and press **F7 (Compile)**.

## Files

- `mt4/Tredfolio_OrderBridge.mq4` — MetaTrader 4 Read-Only Order, Live Quote & Multi-Timeframe OHLC Bar Exporter (`v1.32`).

## License

Files inside this `bridges/` directory are released under the **MIT License** (see root [`LICENSE`](../LICENSE)).
