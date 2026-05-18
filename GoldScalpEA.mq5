//+------------------------------------------------------------------+
//|                                                  GoldScalpEA.mq5 |
//|                        Gold Scalp Mode - XAUUSD M3/M5 Scalper    |
//|                        Immediate Entry on EMA Crossover Signal    |
//+------------------------------------------------------------------+
#property copyright "Gold Scalp EA"
#property link      ""
#property version   "1.00"
#property strict
#property description "Gold Scalp EA for XAUUSD on M3/M5 timeframes."
#property description "Enters IMMEDIATELY on EMA crossover signal - no waiting for candle close."
#property description "Designed for fast scalping during London + New York sessions."

#include <Trade\Trade.mqh>

//+------------------------------------------------------------------+
//| Input Parameters                                                  |
//+------------------------------------------------------------------+
input group "=== Trade Settings ==="
input double   InpLotSize        = 0.10;           // Lot Size
input int      InpStopLoss       = 100;            // Stop Loss (points, 100 pts = $1.00)
input int      InpTakeProfit     = 150;            // Take Profit (points, 150 pts = $1.50)
input int      InpMaxSlippage    = 30;             // Max Slippage (points)
input int      InpMagicNumber    = 20240101;       // Magic Number

input group "=== EMA Settings ==="
input int      InpFastEMA        = 9;              // Fast EMA Period
input int      InpSlowEMA        = 21;             // Slow EMA Period
input ENUM_APPLIED_PRICE InpEMAPrice = PRICE_CLOSE; // EMA Applied Price

input group "=== Filters ==="
input int      InpMaxSpread      = 50;             // Max Spread Filter (points, 0=disabled)
input bool     InpUseSessionFilter = true;         // Use Session Filter (London+NY)
input int      InpSessionStart   = 7;             // Session Start Hour (GMT)
input int      InpSessionEnd     = 17;            // Session End Hour (GMT)

input group "=== Timeframe ==="
input ENUM_TIMEFRAMES InpTimeframe = PERIOD_M5;   // Timeframe (M3 or M5)

//+------------------------------------------------------------------+
//| Global Variables                                                   |
//+------------------------------------------------------------------+
CTrade         trade;
int            handleFastEMA;
int            handleSlowEMA;
string         g_symbol;
double         g_point;
int            g_digits;

//+------------------------------------------------------------------+
//| Detect the correct gold symbol on this broker                     |
//+------------------------------------------------------------------+
string DetectGoldSymbol()
  {
   // Try common gold symbol variants
   string variants[] = {"XAUUSD", "XAUUSD.", "XAUUSDm", "XAUUSD.raw", "XAUUSD#", "Gold", "GOLD", "XAU/USD"};

   for(int i = 0; i < ArraySize(variants); i++)
     {
      if(SymbolInfoInteger(variants[i], SYMBOL_EXIST))
        {
         if(SymbolSelect(variants[i], true))
            return variants[i];
        }
     }

   // If none found, use current chart symbol
   return _Symbol;
  }

//+------------------------------------------------------------------+
//| Expert initialization function                                     |
//+------------------------------------------------------------------+
int OnInit()
  {
   // Detect gold symbol
   g_symbol = DetectGoldSymbol();
   g_point  = SymbolInfoDouble(g_symbol, SYMBOL_POINT);
   g_digits = (int)SymbolInfoInteger(g_symbol, SYMBOL_DIGITS);

   // Validate symbol is gold
   if(StringFind(StringUpper(g_symbol), "XAU") < 0 && StringFind(StringUpper(g_symbol), "GOLD") < 0)
     {
      Print("WARNING: Current symbol (", g_symbol, ") may not be Gold/XAUUSD. EA will continue but verify manually.");
     }

   // Setup trade object
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpMaxSlippage);
   trade.SetTypeFilling(ORDER_FILLING_IOC);
   trade.SetMarginMode();

   // Create EMA indicators on the specified timeframe
   handleFastEMA = iMA(g_symbol, InpTimeframe, InpFastEMA, 0, MODE_EMA, InpEMAPrice);
   handleSlowEMA = iMA(g_symbol, InpTimeframe, InpSlowEMA, 0, MODE_EMA, InpEMAPrice);

   if(handleFastEMA == INVALID_HANDLE || handleSlowEMA == INVALID_HANDLE)
     {
      Print("ERROR: Failed to create EMA indicators. Fast=", handleFastEMA, " Slow=", handleSlowEMA);
      return(INIT_FAILED);
     }

   Print("Gold Scalp EA initialized on ", g_symbol, " | TF=", EnumToString(InpTimeframe),
         " | SL=", InpStopLoss, " pts | TP=", InpTakeProfit, " pts | Lot=", InpLotSize);
   Print("EMA Fast=", InpFastEMA, " | EMA Slow=", InpSlowEMA, " | Max Spread=", InpMaxSpread, " pts");

   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
//| Expert deinitialization function                                    |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(handleFastEMA != INVALID_HANDLE)
      IndicatorRelease(handleFastEMA);
   if(handleSlowEMA != INVALID_HANDLE)
      IndicatorRelease(handleSlowEMA);

   Print("Gold Scalp EA removed. Reason: ", reason);
  }

//+------------------------------------------------------------------+
//| Convert uppercase helper                                           |
//+------------------------------------------------------------------+
string StringUpper(string str)
  {
   string result = str;
   StringToUpper(result);
   return result;
  }

//+------------------------------------------------------------------+
//| Check if we are within trading session (London + NY)               |
//+------------------------------------------------------------------+
bool IsWithinSession()
  {
   if(!InpUseSessionFilter)
      return true;

   MqlDateTime dt;
   TimeToStruct(TimeGMT(), dt);

   int hour = dt.hour;

   if(hour >= InpSessionStart && hour < InpSessionEnd)
      return true;

   return false;
  }

//+------------------------------------------------------------------+
//| Check spread filter                                                |
//+------------------------------------------------------------------+
bool IsSpreadAcceptable()
  {
   if(InpMaxSpread == 0)
      return true;

   long spread = SymbolInfoInteger(g_symbol, SYMBOL_SPREAD);

   if(spread > InpMaxSpread)
     {
      // Only print occasionally to avoid log spam
      static datetime lastSpreadLog = 0;
      if(TimeCurrent() - lastSpreadLog > 60)
        {
         Print("Spread too high: ", spread, " > ", InpMaxSpread, " pts. Skipping entry.");
         lastSpreadLog = TimeCurrent();
        }
      return false;
     }

   return true;
  }

//+------------------------------------------------------------------+
//| Check if EA already has an open position                           |
//+------------------------------------------------------------------+
bool HasOpenPosition()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0)
         continue;

      if(PositionGetInteger(POSITION_MAGIC) == InpMagicNumber &&
         PositionGetString(POSITION_SYMBOL) == g_symbol)
        {
         return true;
        }
     }

   return false;
  }

//+------------------------------------------------------------------+
//| Get EMA values - current tick (index 0) and previous bar (index 1)|
//+------------------------------------------------------------------+
bool GetEMAValues(double &fastCurr, double &fastPrev, double &slowCurr, double &slowPrev)
  {
   double fastBuffer[2], slowBuffer[2];

   // Copy 2 values: index 0 = current forming bar, index 1 = previous closed bar
   if(CopyBuffer(handleFastEMA, 0, 0, 2, fastBuffer) != 2)
      return false;
   if(CopyBuffer(handleSlowEMA, 0, 0, 2, slowBuffer) != 2)
      return false;

   fastCurr = fastBuffer[1]; // Most recent (index 0 in time = last element in array)
   fastPrev = fastBuffer[0]; // One bar back
   slowCurr = slowBuffer[1];
   slowPrev = slowBuffer[0];

   return true;
  }

//+------------------------------------------------------------------+
//| Detect crossover signal                                            |
//| Returns: +1 = bullish crossover, -1 = bearish crossover, 0 = none|
//+------------------------------------------------------------------+
int DetectSignal()
  {
   double fastCurr, fastPrev, slowCurr, slowPrev;

   if(!GetEMAValues(fastCurr, fastPrev, slowCurr, slowPrev))
      return 0;

   // Bullish crossover: fast was below slow, now fast is above slow
   if(fastPrev <= slowPrev && fastCurr > slowCurr)
      return 1;

   // Bearish crossover: fast was above slow, now fast is below slow
   if(fastPrev >= slowPrev && fastCurr < slowCurr)
      return -1;

   return 0;
  }

//+------------------------------------------------------------------+
//| Execute buy order                                                   |
//+------------------------------------------------------------------+
bool ExecuteBuy()
  {
   double ask = SymbolInfoDouble(g_symbol, SYMBOL_ASK);
   double sl  = ask - InpStopLoss * g_point;
   double tp  = ask + InpTakeProfit * g_point;

   // Normalize prices
   sl = NormalizeDouble(sl, g_digits);
   tp = NormalizeDouble(tp, g_digits);

   if(trade.Buy(InpLotSize, g_symbol, ask, sl, tp, "GoldScalp BUY"))
     {
      Print("BUY executed at ", ask, " | SL=", sl, " | TP=", tp);
      return true;
     }
   else
     {
      Print("BUY FAILED: Error=", GetLastError(), " RetCode=", trade.ResultRetcode(),
            " Comment=", trade.ResultComment());
      return false;
     }
  }

//+------------------------------------------------------------------+
//| Execute sell order                                                  |
//+------------------------------------------------------------------+
bool ExecuteSell()
  {
   double bid = SymbolInfoDouble(g_symbol, SYMBOL_BID);
   double sl  = bid + InpStopLoss * g_point;
   double tp  = bid - InpTakeProfit * g_point;

   // Normalize prices
   sl = NormalizeDouble(sl, g_digits);
   tp = NormalizeDouble(tp, g_digits);

   if(trade.Sell(InpLotSize, g_symbol, bid, sl, tp, "GoldScalp SELL"))
     {
      Print("SELL executed at ", bid, " | SL=", sl, " | TP=", tp);
      return true;
     }
   else
     {
      Print("SELL FAILED: Error=", GetLastError(), " RetCode=", trade.ResultRetcode(),
            " Comment=", trade.ResultComment());
      return false;
     }
  }

//+------------------------------------------------------------------+
//| Expert tick function - executes on EVERY tick for immediate entry  |
//+------------------------------------------------------------------+
void OnTick()
  {
   // Skip if outside trading session
   if(!IsWithinSession())
      return;

   // Skip if already have an open position (one trade at a time)
   if(HasOpenPosition())
      return;

   // Skip if spread is too wide
   if(!IsSpreadAcceptable())
      return;

   // Detect crossover signal on every tick - NO waiting for candle close
   int signal = DetectSignal();

   if(signal == 0)
      return;

   // Execute immediately on signal detection
   if(signal == 1)
     {
      ExecuteBuy();
     }
   else if(signal == -1)
     {
      ExecuteSell();
     }
  }
//+------------------------------------------------------------------+
