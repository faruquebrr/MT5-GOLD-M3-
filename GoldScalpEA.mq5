//+------------------------------------------------------------------+
//|                                                  GoldScalpEA.mq5 |
//|                        Gold Scalp Mode - XAUUSD M3/M5 Scalper    |
//|                        Multi-Confluence Entry with Auto-Detection |
//+------------------------------------------------------------------+
#property copyright "Gold Scalp EA v2.0"
#property link      ""
#property version   "2.00"
#property strict
#property description "Gold Scalp EA v2.0 - Auto-detects XAUUSD and adjusts environment."
#property description "Multi-confluence: EMA crossover + RSI + ATR volatility + HTF trend."
#property description "Designed for M3/M5 scalping during London + New York sessions."

#include <Trade\Trade.mqh>

//+------------------------------------------------------------------+
//| Input Parameters                                                  |
//+------------------------------------------------------------------+
input group "=== Trade Settings ==="
input double   InpLotSize        = 0.10;           // Lot Size
input double   InpSLDollars      = 1.50;           // Stop Loss in $ (e.g. 1.50 = $1.50 move)
input double   InpTPDollars      = 2.50;           // Take Profit in $ (e.g. 2.50 = $2.50 move)
input int      InpMaxSlippage    = 30;             // Max Slippage (points)
input int      InpMagicNumber    = 20240101;       // Magic Number
input int      InpMaxTrades      = 1;              // Max Simultaneous Trades

input group "=== EMA Crossover Settings ==="
input int      InpFastEMA        = 9;              // Fast EMA Period
input int      InpSlowEMA        = 21;             // Slow EMA Period
input ENUM_APPLIED_PRICE InpEMAPrice = PRICE_CLOSE; // EMA Applied Price

input group "=== RSI Confluence ==="
input bool     InpUseRSI         = true;           // Use RSI Filter
input int      InpRSIPeriod      = 14;             // RSI Period
input double   InpRSIBuyBelow    = 65.0;           // RSI must be below this for BUY (not overbought)
input double   InpRSISellAbove   = 35.0;           // RSI must be above this for SELL (not oversold)

input group "=== ATR Volatility Filter ==="
input bool     InpUseATR         = true;           // Use ATR Volatility Filter
input int      InpATRPeriod      = 14;             // ATR Period
input double   InpATRMinMultiple = 0.5;            // Min ATR multiple (skip low volatility)
input double   InpATRMaxMultiple = 3.0;            // Max ATR multiple (skip extreme volatility)
input bool     InpATRDynamicSL   = true;           // Use ATR-based dynamic SL/TP

input group "=== Higher Timeframe Trend Filter ==="
input bool     InpUseHTFTrend    = true;           // Use HTF Trend Filter
input ENUM_TIMEFRAMES InpHTFTimeframe = PERIOD_M15; // HTF for trend (M15 for scalp)
input int      InpHTFEMAPeriod   = 50;             // HTF EMA period for trend

input group "=== Session & Spread Filters ==="
input int      InpMaxSpread      = 40;             // Max Spread (points, 0=disabled)
input bool     InpUseSessionFilter = true;         // Use Session Filter
input int      InpLondonStart    = 7;              // London Session Start (GMT)
input int      InpNYEnd          = 17;             // NY Session End (GMT)
input int      InpAvoidNewsMinutes = 5;            // Minutes to avoid around session open

input group "=== Trade Management ==="
input bool     InpUseBreakeven   = true;           // Move SL to Breakeven
input double   InpBEActivateDollars = 1.00;        // Activate BE after $X profit
input double   InpBELockDollars  = 0.20;           // Lock $X profit at BE
input bool     InpUseTrailingStop = true;          // Use Trailing Stop
input double   InpTrailStartDollars = 1.50;        // Start trailing after $X profit
input double   InpTrailStepDollars = 0.50;         // Trail step in $

input group "=== Cooldown & Safety ==="
input int      InpSignalCooldownSec = 180;         // Seconds between signals (prevent re-fire)
input int      InpMaxDailyTrades = 10;             // Max trades per day (0=unlimited)
input double   InpMaxDailyLoss   = 50.0;           // Max daily loss $ (0=disabled)

//+------------------------------------------------------------------+
//| Global Variables                                                   |
//+------------------------------------------------------------------+
CTrade         trade;
int            handleFastEMA;
int            handleSlowEMA;
int            handleRSI;
int            handleATR;
int            handleHTFEMA;
string         g_symbol;
double         g_point;
int            g_digits;
double         g_tickSize;
double         g_tickValue;
bool           g_isGold;
ENUM_TIMEFRAMES g_activeTimeframe;
datetime       g_lastSignalTime;
int            g_dailyTradeCount;
datetime       g_lastDayChecked;
double         g_dailyPnL;

//+------------------------------------------------------------------+
//| Auto-detect if current symbol is Gold/XAUUSD                      |
//+------------------------------------------------------------------+
bool IsGoldSymbol(string symbol)
  {
   string upper = symbol;
   StringToUpper(upper);
   
   if(StringFind(upper, "XAU") >= 0) return true;
   if(StringFind(upper, "GOLD") >= 0) return true;
   
   // Check by price range - gold is typically 1000-3000+
   double bid = SymbolInfoDouble(symbol, SYMBOL_BID);
   if(bid > 900.0 && bid < 4000.0)
     {
      // Additional check: point value typical for gold
      double point = SymbolInfoDouble(symbol, SYMBOL_POINT);
      if(point == 0.01 || point == 0.001)
         return true;
     }
   
   return false;
  }

//+------------------------------------------------------------------+
//| Detect best fill policy for broker                                 |
//+------------------------------------------------------------------+
ENUM_ORDER_TYPE_FILLING DetectFillPolicy()
  {
   long fillMode = SymbolInfoInteger(g_symbol, SYMBOL_FILLING_MODE);
   
   if((fillMode & SYMBOL_FILLING_FOK) == SYMBOL_FILLING_FOK)
      return ORDER_FILLING_FOK;
   if((fillMode & SYMBOL_FILLING_IOC) == SYMBOL_FILLING_IOC)
      return ORDER_FILLING_IOC;
   
   return ORDER_FILLING_RETURN;
  }

//+------------------------------------------------------------------+
//| Auto-adjust environment for Gold scalping                          |
//+------------------------------------------------------------------+
void AdjustGoldEnvironment()
  {
   g_tickSize  = SymbolInfoDouble(g_symbol, SYMBOL_TRADE_TICK_SIZE);
   g_tickValue = SymbolInfoDouble(g_symbol, SYMBOL_TRADE_TICK_VALUE);
   
   // Detect active timeframe from chart
   ENUM_TIMEFRAMES chartTF = (ENUM_TIMEFRAMES)Period();
   
   // For gold scalping, prefer M3 or M5
   if(chartTF == PERIOD_M3 || chartTF == PERIOD_M5)
      g_activeTimeframe = chartTF;
   else if(chartTF == PERIOD_M1 || chartTF == PERIOD_M2 || chartTF == PERIOD_M4)
      g_activeTimeframe = PERIOD_M3; // Snap to M3 for very low TFs
   else
      g_activeTimeframe = PERIOD_M5; // Default to M5 for higher TFs
   
   Print("Gold Environment: Symbol=", g_symbol, " | Chart TF=", EnumToString(chartTF),
         " | Active TF=", EnumToString(g_activeTimeframe));
   Print("Gold Tick Size=", g_tickSize, " | Tick Value=", g_tickValue,
         " | Point=", g_point, " | Digits=", g_digits);
  }

//+------------------------------------------------------------------+
//| Convert dollar amount to points for SL/TP                          |
//+------------------------------------------------------------------+
double DollarsToPoints(double dollars)
  {
   if(g_tickSize == 0 || g_tickValue == 0)
      return dollars / g_point;
   
   // dollars / tickValue = number of ticks, then * tickSize / point = points
   double ticks = dollars / g_tickValue;
   double priceDistance = ticks * g_tickSize;
   return priceDistance / g_point;
  }

//+------------------------------------------------------------------+
//| Convert dollar amount to price distance                            |
//+------------------------------------------------------------------+
double DollarsToPriceDistance(double dollars)
  {
   if(g_tickSize == 0 || g_tickValue == 0)
      return dollars; // Fallback: assume 1 point = $0.01 for gold
   
   double ticks = dollars / g_tickValue;
   return ticks * g_tickSize;
  }

//+------------------------------------------------------------------+
//| Expert initialization function                                     |
//+------------------------------------------------------------------+
int OnInit()
  {
   // Use chart symbol directly - user should attach EA to gold chart
   g_symbol = _Symbol;
   g_point  = SymbolInfoDouble(g_symbol, SYMBOL_POINT);
   g_digits = (int)SymbolInfoInteger(g_symbol, SYMBOL_DIGITS);
   
   // Auto-detect if this is gold
   g_isGold = IsGoldSymbol(g_symbol);
   
   if(!g_isGold)
     {
      Print("WARNING: ", g_symbol, " does not appear to be Gold/XAUUSD.");
      Print("EA will still run but Gold-specific optimizations are disabled.");
     }
   else
     {
      Print("GOLD DETECTED: ", g_symbol, " - Activating Gold Scalp Mode");
      AdjustGoldEnvironment();
     }
   
   // If not gold, just use chart timeframe
   if(!g_isGold)
      g_activeTimeframe = (ENUM_TIMEFRAMES)Period();
   
   // Setup trade object with auto-detected fill policy
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpMaxSlippage);
   trade.SetTypeFilling(DetectFillPolicy());
   trade.SetMarginMode();
   
   // Create indicators on active timeframe
   handleFastEMA = iMA(g_symbol, g_activeTimeframe, InpFastEMA, 0, MODE_EMA, InpEMAPrice);
   handleSlowEMA = iMA(g_symbol, g_activeTimeframe, InpSlowEMA, 0, MODE_EMA, InpEMAPrice);
   
   if(handleFastEMA == INVALID_HANDLE || handleSlowEMA == INVALID_HANDLE)
     {
      Print("ERROR: Failed to create EMA indicators");
      return(INIT_FAILED);
     }
   
   // RSI indicator
   if(InpUseRSI)
     {
      handleRSI = iRSI(g_symbol, g_activeTimeframe, InpRSIPeriod, PRICE_CLOSE);
      if(handleRSI == INVALID_HANDLE)
        {
         Print("ERROR: Failed to create RSI indicator");
         return(INIT_FAILED);
        }
     }
   
   // ATR indicator
   if(InpUseATR)
     {
      handleATR = iATR(g_symbol, g_activeTimeframe, InpATRPeriod);
      if(handleATR == INVALID_HANDLE)
        {
         Print("ERROR: Failed to create ATR indicator");
         return(INIT_FAILED);
        }
     }
   
   // HTF trend EMA
   if(InpUseHTFTrend)
     {
      handleHTFEMA = iMA(g_symbol, InpHTFTimeframe, InpHTFEMAPeriod, 0, MODE_EMA, PRICE_CLOSE);
      if(handleHTFEMA == INVALID_HANDLE)
        {
         Print("ERROR: Failed to create HTF EMA indicator");
         return(INIT_FAILED);
        }
     }
   
   // Initialize state
   g_lastSignalTime = 0;
   g_dailyTradeCount = 0;
   g_lastDayChecked = 0;
   g_dailyPnL = 0;
   
   Print("=== Gold Scalp EA v2.0 Initialized ===");
   Print("Symbol=", g_symbol, " | Gold=", g_isGold, " | TF=", EnumToString(g_activeTimeframe));
   Print("SL=$", InpSLDollars, " | TP=$", InpTPDollars, " | Lot=", InpLotSize);
   Print("Confluences: RSI=", InpUseRSI, " ATR=", InpUseATR, " HTF=", InpUseHTFTrend);
   Print("Cooldown=", InpSignalCooldownSec, "s | MaxDaily=", InpMaxDailyTrades);
   
   return(INIT_SUCCEEDED);
  }



//+------------------------------------------------------------------+
//| Expert deinitialization function                                    |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(handleFastEMA != INVALID_HANDLE) IndicatorRelease(handleFastEMA);
   if(handleSlowEMA != INVALID_HANDLE) IndicatorRelease(handleSlowEMA);
   if(InpUseRSI && handleRSI != INVALID_HANDLE) IndicatorRelease(handleRSI);
   if(InpUseATR && handleATR != INVALID_HANDLE) IndicatorRelease(handleATR);
   if(InpUseHTFTrend && handleHTFEMA != INVALID_HANDLE) IndicatorRelease(handleHTFEMA);
   
   Print("Gold Scalp EA removed. Reason: ", reason);
  }

//+------------------------------------------------------------------+
//| Check if within trading session (London + NY overlap preferred)    |
//+------------------------------------------------------------------+
bool IsWithinSession()
  {
   if(!InpUseSessionFilter)
      return true;
   
   MqlDateTime dt;
   TimeToStruct(TimeGMT(), dt);
   int hour = dt.hour;
   int minute = dt.min;
   
   // Must be within London open to NY close
   if(hour < InpLondonStart || hour >= InpNYEnd)
      return false;
   
   // Avoid first X minutes of session open (spread spikes)
   if(hour == InpLondonStart && minute < InpAvoidNewsMinutes)
      return false;
   
   return true;
  }

//+------------------------------------------------------------------+
//| Check spread filter                                                |
//+------------------------------------------------------------------+
bool IsSpreadOK()
  {
   if(InpMaxSpread == 0)
      return true;
   
   long spread = SymbolInfoInteger(g_symbol, SYMBOL_SPREAD);
   
   if(spread > InpMaxSpread)
     {
      static datetime lastLog = 0;
      if(TimeCurrent() - lastLog > 60)
        {
         Print("Spread too high: ", spread, " > ", InpMaxSpread);
         lastLog = TimeCurrent();
        }
      return false;
     }
   return true;
  }

//+------------------------------------------------------------------+
//| Count open positions for this EA                                   |
//+------------------------------------------------------------------+
int CountOpenPositions()
  {
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      
      if(PositionGetInteger(POSITION_MAGIC) == InpMagicNumber &&
         PositionGetString(POSITION_SYMBOL) == g_symbol)
         count++;
     }
   return count;
  }

//+------------------------------------------------------------------+
//| Check daily trade limits and P&L                                   |
//+------------------------------------------------------------------+
bool IsDailyLimitOK()
  {
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   datetime today = StringToTime(IntegerToString(dt.year) + "." + 
                                  IntegerToString(dt.mon) + "." + 
                                  IntegerToString(dt.day));
   
   // Reset daily counters on new day
   if(today != g_lastDayChecked)
     {
      g_lastDayChecked = today;
      g_dailyTradeCount = 0;
      g_dailyPnL = 0;
      
      // Recalculate from history
      HistorySelect(today, TimeCurrent());
      for(int i = 0; i < HistoryDealsTotal(); i++)
        {
         ulong ticket = HistoryDealGetTicket(i);
         if(ticket == 0) continue;
         if(HistoryDealGetInteger(ticket, DEAL_MAGIC) != InpMagicNumber) continue;
         if(HistoryDealGetString(ticket, DEAL_SYMBOL) != g_symbol) continue;
         
         long dealEntry = HistoryDealGetInteger(ticket, DEAL_ENTRY);
         if(dealEntry == DEAL_ENTRY_IN)
            g_dailyTradeCount++;
         
         g_dailyPnL += HistoryDealGetDouble(ticket, DEAL_PROFIT) +
                       HistoryDealGetDouble(ticket, DEAL_COMMISSION) +
                       HistoryDealGetDouble(ticket, DEAL_SWAP);
        }
     }
   
   // Check max daily trades
   if(InpMaxDailyTrades > 0 && g_dailyTradeCount >= InpMaxDailyTrades)
     {
      static datetime lastLimitLog = 0;
      if(TimeCurrent() - lastLimitLog > 300)
        {
         Print("Daily trade limit reached: ", g_dailyTradeCount, "/", InpMaxDailyTrades);
         lastLimitLog = TimeCurrent();
        }
      return false;
     }
   
   // Check max daily loss
   if(InpMaxDailyLoss > 0 && g_dailyPnL <= -InpMaxDailyLoss)
     {
      static datetime lastLossLog = 0;
      if(TimeCurrent() - lastLossLog > 300)
        {
         Print("Daily loss limit reached: $", g_dailyPnL, " / -$", InpMaxDailyLoss);
         lastLossLog = TimeCurrent();
        }
      return false;
     }
   
   return true;
  }

//+------------------------------------------------------------------+
//| Check signal cooldown (prevent rapid re-fire)                      |
//+------------------------------------------------------------------+
bool IsCooldownOK()
  {
   if(InpSignalCooldownSec <= 0)
      return true;
   
   if(TimeCurrent() - g_lastSignalTime < InpSignalCooldownSec)
      return false;
   
   return true;
  }

//+------------------------------------------------------------------+
//| Get EMA values from CLOSED bars only (index 1 and 2)              |
//| This prevents false signals from the forming bar                   |
//+------------------------------------------------------------------+
bool GetEMAValues(double &fastCurr, double &fastPrev, double &slowCurr, double &slowPrev)
  {
   double fastBuffer[3], slowBuffer[3];
   
   // Copy 3 values: [0]=2 bars ago, [1]=previous closed bar, [2]=current forming
   // We use index 1 and 2 for CLOSED bar crossover detection
   if(CopyBuffer(handleFastEMA, 0, 0, 3, fastBuffer) != 3)
      return false;
   if(CopyBuffer(handleSlowEMA, 0, 0, 3, slowBuffer) != 3)
      return false;
   
   // Use CLOSED bars only: index 1 (last closed) and index 0 (2 bars ago)
   // In CopyBuffer with start=0, count=3: array[0]=oldest, array[2]=newest(forming)
   fastCurr = fastBuffer[1]; // Last fully closed bar
   fastPrev = fastBuffer[0]; // Two bars ago (closed)
   slowCurr = slowBuffer[1];
   slowPrev = slowBuffer[0];
   
   return true;
  }

//+------------------------------------------------------------------+
//| Get RSI value (last closed bar)                                    |
//+------------------------------------------------------------------+
double GetRSI()
  {
   double rsiBuffer[2];
   if(CopyBuffer(handleRSI, 0, 1, 2, rsiBuffer) != 2)
      return 50.0; // Neutral on failure
   
   return rsiBuffer[1]; // Most recent closed bar
  }

//+------------------------------------------------------------------+
//| Get ATR value (last closed bar)                                    |
//+------------------------------------------------------------------+
double GetATR()
  {
   double atrBuffer[2];
   if(CopyBuffer(handleATR, 0, 1, 2, atrBuffer) != 2)
      return 0;
   
   return atrBuffer[1];
  }

//+------------------------------------------------------------------+
//| Get ATR average for comparison                                     |
//+------------------------------------------------------------------+
double GetATRAverage()
  {
   double atrBuffer[20];
   if(CopyBuffer(handleATR, 0, 1, 20, atrBuffer) != 20)
      return 0;
   
   double sum = 0;
   for(int i = 0; i < 20; i++)
      sum += atrBuffer[i];
   
   return sum / 20.0;
  }

//+------------------------------------------------------------------+
//| Check ATR volatility is in acceptable range                        |
//+------------------------------------------------------------------+
bool IsATRAcceptable()
  {
   if(!InpUseATR)
      return true;
   
   double currentATR = GetATR();
   double avgATR = GetATRAverage();
   
   if(avgATR == 0)
      return true;
   
   double ratio = currentATR / avgATR;
   
   if(ratio < InpATRMinMultiple)
     {
      // Too quiet - skip
      return false;
     }
   
   if(ratio > InpATRMaxMultiple)
     {
      // Too volatile (news spike) - skip
      return false;
     }
   
   return true;
  }

//+------------------------------------------------------------------+
//| Check Higher Timeframe trend alignment                             |
//| Returns: +1 bullish trend, -1 bearish trend, 0 = no clear trend   |
//+------------------------------------------------------------------+
int GetHTFTrend()
  {
   if(!InpUseHTFTrend)
      return 0; // No filter = allow both directions
   
   double htfEMA[1];
   if(CopyBuffer(handleHTFEMA, 0, 1, 1, htfEMA) != 1)
      return 0;
   
   // Get current price relative to HTF EMA
   double bid = SymbolInfoDouble(g_symbol, SYMBOL_BID);
   double distance = MathAbs(bid - htfEMA[0]);
   double minDistance = 0.30; // At least $0.30 away from HTF EMA for clear trend
   
   if(g_isGold)
      minDistance = 0.50; // Gold needs bigger buffer
   
   if(bid > htfEMA[0] + minDistance)
      return 1;  // Bullish - price above HTF EMA
   if(bid < htfEMA[0] - minDistance)
      return -1; // Bearish - price below HTF EMA
   
   return 0; // Near HTF EMA = choppy zone, skip
  }

//+------------------------------------------------------------------+
//| Check RSI confluence                                               |
//| For BUY: RSI should NOT be overbought                              |
//| For SELL: RSI should NOT be oversold                               |
//+------------------------------------------------------------------+
bool IsRSIConfluent(int direction)
  {
   if(!InpUseRSI)
      return true;
   
   double rsi = GetRSI();
   
   if(direction == 1) // BUY signal
     {
      // Don't buy into overbought
      if(rsi > InpRSIBuyBelow)
         return false;
      // Bonus: RSI should be rising (not required but helps)
      return true;
     }
   
   if(direction == -1) // SELL signal
     {
      // Don't sell into oversold
      if(rsi < InpRSISellAbove)
         return false;
      return true;
     }
   
   return true;
  }



//+------------------------------------------------------------------+
//| Detect crossover signal from CLOSED bars                           |
//| Returns: +1 = bullish, -1 = bearish, 0 = none                    |
//+------------------------------------------------------------------+
int DetectCrossoverSignal()
  {
   double fastCurr, fastPrev, slowCurr, slowPrev;
   
   if(!GetEMAValues(fastCurr, fastPrev, slowCurr, slowPrev))
      return 0;
   
   // Bullish: fast crossed above slow on last closed bar
   if(fastPrev <= slowPrev && fastCurr > slowCurr)
      return 1;
   
   // Bearish: fast crossed below slow on last closed bar
   if(fastPrev >= slowPrev && fastCurr < slowCurr)
      return -1;
   
   return 0;
  }

//+------------------------------------------------------------------+
//| Full multi-confluence signal check                                 |
//| Returns: +1 = BUY, -1 = SELL, 0 = no trade                       |
//+------------------------------------------------------------------+
int GetTradeSignal()
  {
   // Step 1: EMA crossover on closed bar
   int crossSignal = DetectCrossoverSignal();
   if(crossSignal == 0)
      return 0;
   
   // Step 2: RSI confluence
   if(!IsRSIConfluent(crossSignal))
     {
      Print("Signal filtered by RSI. Direction=", crossSignal);
      return 0;
     }
   
   // Step 3: ATR volatility check
   if(!IsATRAcceptable())
     {
      Print("Signal filtered by ATR volatility.");
      return 0;
     }
   
   // Step 4: HTF trend alignment
   int htfTrend = GetHTFTrend();
   if(htfTrend != 0) // If we have a clear HTF trend
     {
      // Only trade in direction of HTF trend
      if(crossSignal != htfTrend)
        {
         Print("Signal filtered by HTF trend. Signal=", crossSignal, " HTF=", htfTrend);
         return 0;
        }
     }
   // If htfTrend==0 (no clear trend), allow both directions from crossover
   
   return crossSignal;
  }

//+------------------------------------------------------------------+
//| Calculate dynamic SL based on ATR                                  |
//+------------------------------------------------------------------+
double GetDynamicSL()
  {
   if(InpATRDynamicSL && InpUseATR)
     {
      double atr = GetATR();
      if(atr > 0)
        {
         // SL = 1.5x ATR (gives room for gold's noise)
         double atrSL = atr * 1.5;
         double dollarSL = DollarsToPriceDistance(InpSLDollars);
         
         // Use the larger of ATR-based or fixed SL (protect against tight stops)
         return MathMax(atrSL, dollarSL * 0.5);
        }
     }
   
   return DollarsToPriceDistance(InpSLDollars);
  }

//+------------------------------------------------------------------+
//| Calculate dynamic TP based on ATR                                  |
//+------------------------------------------------------------------+
double GetDynamicTP()
  {
   if(InpATRDynamicSL && InpUseATR)
     {
      double atr = GetATR();
      if(atr > 0)
        {
         // TP = 2.0x ATR (reward:risk > 1)
         double atrTP = atr * 2.0;
         double dollarTP = DollarsToPriceDistance(InpTPDollars);
         
         // Use the larger of ATR-based or fixed TP
         return MathMax(atrTP, dollarTP * 0.5);
        }
     }
   
   return DollarsToPriceDistance(InpTPDollars);
  }

//+------------------------------------------------------------------+
//| Execute BUY order                                                  |
//+------------------------------------------------------------------+
bool ExecuteBuy()
  {
   double ask = SymbolInfoDouble(g_symbol, SYMBOL_ASK);
   
   double slDistance = GetDynamicSL();
   double tpDistance = GetDynamicTP();
   
   double sl = NormalizeDouble(ask - slDistance, g_digits);
   double tp = NormalizeDouble(ask + tpDistance, g_digits);
   
   string comment = StringFormat("GoldScalp BUY|SL$%.2f|TP$%.2f", slDistance, tpDistance);
   
   if(trade.Buy(InpLotSize, g_symbol, ask, sl, tp, comment))
     {
      Print("BUY @ ", ask, " | SL=", sl, " ($", slDistance, ") | TP=", tp, " ($", tpDistance, ")");
      g_lastSignalTime = TimeCurrent();
      g_dailyTradeCount++;
      return true;
     }
   else
     {
      Print("BUY FAILED: Err=", GetLastError(), " Ret=", trade.ResultRetcode(),
            " ", trade.ResultComment());
      return false;
     }
  }

//+------------------------------------------------------------------+
//| Execute SELL order                                                  |
//+------------------------------------------------------------------+
bool ExecuteSell()
  {
   double bid = SymbolInfoDouble(g_symbol, SYMBOL_BID);
   
   double slDistance = GetDynamicSL();
   double tpDistance = GetDynamicTP();
   
   double sl = NormalizeDouble(bid + slDistance, g_digits);
   double tp = NormalizeDouble(bid - tpDistance, g_digits);
   
   string comment = StringFormat("GoldScalp SELL|SL$%.2f|TP$%.2f", slDistance, tpDistance);
   
   if(trade.Sell(InpLotSize, g_symbol, bid, sl, tp, comment))
     {
      Print("SELL @ ", bid, " | SL=", sl, " ($", slDistance, ") | TP=", tp, " ($", tpDistance, ")");
      g_lastSignalTime = TimeCurrent();
      g_dailyTradeCount++;
      return true;
     }
   else
     {
      Print("SELL FAILED: Err=", GetLastError(), " Ret=", trade.ResultRetcode(),
            " ", trade.ResultComment());
      return false;
     }
  }

//+------------------------------------------------------------------+
//| Manage open positions: Breakeven + Trailing Stop                   |
//+------------------------------------------------------------------+
void ManageOpenPositions()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      
      if(PositionGetInteger(POSITION_MAGIC) != InpMagicNumber) continue;
      if(PositionGetString(POSITION_SYMBOL) != g_symbol) continue;
      
      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);
      double currentSL = PositionGetDouble(POSITION_SL);
      double currentTP = PositionGetDouble(POSITION_TP);
      long posType = PositionGetInteger(POSITION_TYPE);
      
      double bid = SymbolInfoDouble(g_symbol, SYMBOL_BID);
      double ask = SymbolInfoDouble(g_symbol, SYMBOL_ASK);
      
      double profit = 0;
      double currentPrice = 0;
      
      if(posType == POSITION_TYPE_BUY)
        {
         currentPrice = bid;
         profit = currentPrice - openPrice;
        }
      else
        {
         currentPrice = ask;
         profit = openPrice - currentPrice;
        }
      
      // Breakeven logic
      if(InpUseBreakeven)
        {
         double beActivate = DollarsToPriceDistance(InpBEActivateDollars);
         double beLock = DollarsToPriceDistance(InpBELockDollars);
         
         if(profit >= beActivate)
           {
            double newSL = 0;
            if(posType == POSITION_TYPE_BUY)
              {
               newSL = NormalizeDouble(openPrice + beLock, g_digits);
               if(currentSL < newSL)
                  trade.PositionModify(ticket, newSL, currentTP);
              }
            else
              {
               newSL = NormalizeDouble(openPrice - beLock, g_digits);
               if(currentSL > newSL || currentSL == 0)
                  trade.PositionModify(ticket, newSL, currentTP);
              }
           }
        }
      
      // Trailing stop logic
      if(InpUseTrailingStop)
        {
         double trailStart = DollarsToPriceDistance(InpTrailStartDollars);
         double trailStep = DollarsToPriceDistance(InpTrailStepDollars);
         
         if(profit >= trailStart)
           {
            double newSL = 0;
            if(posType == POSITION_TYPE_BUY)
              {
               newSL = NormalizeDouble(currentPrice - trailStep, g_digits);
               if(newSL > currentSL && newSL > openPrice)
                  trade.PositionModify(ticket, newSL, currentTP);
              }
            else
              {
               newSL = NormalizeDouble(currentPrice + trailStep, g_digits);
               if((newSL < currentSL || currentSL == 0) && newSL < openPrice)
                  trade.PositionModify(ticket, newSL, currentTP);
              }
           }
        }
     }
  }

//+------------------------------------------------------------------+
//| Expert tick function                                               |
//+------------------------------------------------------------------+
void OnTick()
  {
   // Always manage open positions (breakeven, trailing)
   ManageOpenPositions();
   
   // --- Entry Logic Filters ---
   
   // Session filter
   if(!IsWithinSession())
      return;
   
   // Max open positions
   if(CountOpenPositions() >= InpMaxTrades)
      return;
   
   // Spread filter
   if(!IsSpreadOK())
      return;
   
   // Daily limits
   if(!IsDailyLimitOK())
      return;
   
   // Cooldown between signals
   if(!IsCooldownOK())
      return;
   
   // --- New Bar Detection (only check signal on new bar) ---
   static datetime lastBarTime = 0;
   datetime currentBarTime = iTime(g_symbol, g_activeTimeframe, 0);
   
   if(currentBarTime == lastBarTime)
      return; // Same bar - skip (prevents re-firing on every tick)
   
   lastBarTime = currentBarTime;
   
   // --- Multi-Confluence Signal ---
   int signal = GetTradeSignal();
   
   if(signal == 0)
      return;
   
   // Execute trade
   if(signal == 1)
      ExecuteBuy();
   else if(signal == -1)
      ExecuteSell();
  }
//+------------------------------------------------------------------+
