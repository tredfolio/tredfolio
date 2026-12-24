# Tredfolio Open-Source Read-Only Broker Bridges

Every broker bridge shipped with Tredfolio is **100% open-source, auditable, and strictly read-only**.

## Security Audit Checklist

You can verify in under 60 seconds by inspecting any bridge file below:

1. **Zero Trade Execution**: Search the files for `OrderSend`, `OrderModify`, `OrderClose`, `OrderDelete`, `ExecuteMarketOrder`, `EnterLong`, or `WebRequest` — **none exist**.
2. **Zero Network Calls**: None of the bridges open sockets, make HTTP requests, or require MetaTrader's "Allow WebRequest" or "Allow DLL imports" checkboxes.
3. **Strictly Local Export**: Each bridge writes pure UTF-8 JSON snapshots (using pure ASCII `"BUY"` / `"SELL"` directions, `isDemo` account flags, and `timeframe` / `chartTimeframe` metadata) only to your local MetaTrader `Common\Files\TradingNotes\` or `%LOCALAPPDATA%\TradingNotes\BridgeInbox\` folder.
4. **Build It Yourself**: Prefer never running precompiled binaries? Simply copy the `.mq4` / `.mq5` / `.cs` source file into your terminal's `Experts` / `Robots` / `Indicators` folder, review every line, and compile it yourself.

## Included Open-Source Bridges

| Platform | Source File | Version | Local Output Directory |
| :--- | :--- | :---: | :--- |
| **MetaTrader 4 (MT4)** | [`mt4/Tredfolio_OrderBridge.mq4`](mt4/Tredfolio_OrderBridge.mq4) | `v1.34` | `MetaQuotes/Terminal/Common/Files/TradingNotes/` |
| **MetaTrader 5 (MT5)** | [`mt5/Tredfolio_OrderBridge.mq5`](mt5/Tredfolio_OrderBridge.mq5) | `v1.34` | `MetaQuotes/Terminal/Common/Files/TradingNotes/` |
| **cTrader** | [`ctrader/TradingNotes_cTraderBridge.cs`](ctrader/TradingNotes_cTraderBridge.cs) | `v1.2` | `%LOCALAPPDATA%\TradingNotes\BridgeInbox\` |
| **NinjaTrader 8** | [`ninjatrader/TradingNotes_NinjaTraderBridge.cs`](ninjatrader/TradingNotes_NinjaTraderBridge.cs) | `v1.2` | `%LOCALAPPDATA%\TradingNotes\BridgeInbox\` |

## License

All files inside this `bridges/` directory are released under the **MIT License** (see root [`LICENSE`](../LICENSE)).
