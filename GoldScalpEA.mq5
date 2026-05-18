//+------------------------------------------------------------------+
//|                                                  GoldScalpEA.mq5 |
//|                        Gold Scalp Mode - XAUUSD M1/M2/M3/M5      |
//|        Immediate entry on EMA cross, with retry on missed bars   |
//+------------------------------------------------------------------+
#property copyright "Gold Scalp EA"
#property link      ""
#property version   "1.10"
#property strict
#property description "Gold Scalp EA for XAUUSD on low timeframes (M1/M2/M3/M5)."
#property description "Enters on EMA crossover signal. If the entry is blocked"
#property description "(spread/session/open position), the signal is kept active"
#property description "for InpSignalValidBars bars and retried every tick."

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
input int      InpSessionStart   = 7;              // Session Start Hour (GMT)
input int      InpSessionEnd     = 17;             // Session End Hour (GMT)

input group "=== Timeframe ==="
input ENUM_TIMEFRAMES InpTimeframe = PERIOD_M3;    // Timeframe (M1/M2/M3/M5)

input group "=== Signal Persistence ==="
input int      InpSignalValidBars = 3;             // Keep retrying entry for N bars after cross (0=only on cross bar)
input bool     InpUseClosedBarConfirm = true;      // Also detect cross on just-closed bar (catches missed signals)
input bool     InpVerboseLogging    = true;        // Log every signal/skip reason in journal

//+------------------------------------------------------------------+
//| Global Variables                                                  |
//+------------------------------------------------------------------+
CTrade         trade;
int            handleFastEMA;
int            handleSlowEMA;
string         g_symbol;
double         g_point;
int            g_digits;

// --- Pending signal state (so we don't lose a cross when the entry is blocked) ---
int            g_pendingDir       = 0;   // +1 = buy, -1 = sell, 0 = none
datetime       g_pendingBarTime   = 0;   // bar time when the pending signal was first detected
int            g_tradedDir        = 0;   // direction of the LAST signal we already traded (avoids re-trade)
datetime       g_tradedBarTime    = 0;   // bar time of the LAST signal we already traded

//+------------------------------------------------------------------+
//| Convert uppercase helper                                          |
//+------------------------------------------------------------------+
string StringUpperCopy(string str)
  {
   string result = str;
   StringToUpper(result);
   return result;
  }

//+------------------------------------------------------------------+
//| Detect the correct gold symbol on this broker                     |
//+------------------------------------------------------------------+
string DetectGoldSymbol()
  {
   string variants[] = {"XAUUSD", "XAUUSD.", "XAUUSDm", "XAUUSD.raw", "XAUUSD#", "Gold", "GOLD", "XAU/USD"};

   for(int i = 0; i < ArraySize(variants); i++)
     {
      if(SymbolInfoInteger(variants[i], SYMBOL_EXIST))
        {
         if(SymbolSelect(variants[i], true))
            return variants[i];
        }
     }
   return _Symbol;
  }

//+------------------------------------------------------------------+
//| Expert initialization                                             |
//+------------------------------------------------------------------+
int OnInit()
  {
   g_symbol = DetectGoldSymbol();
   g_point  = SymbolInfoDouble(g_symbol, SYMBOL_POINT);
   g_digits = (int)SymbolInfoInteger(g_symbol, SYMBOL_DIGITS);

   if(StringFind(StringUpperCopy(g_symbol), "XAU")  < 0 &&
      StringFind(StringUpperCopy(g_symbol), "GOLD") < 0)
     {
      Print("WARNING: Current symbol (", g_symbol, ") may not be Gold/XAUUSD. EA continues but verify manually.");
     }

   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(InpMaxSlippage);
   trade.SetTypeFilling(ORDER_FILLING_IOC);
   trade.SetMarginMode();

   handleFastEMA = iMA(g_symbol, InpTimeframe, InpFastEMA, 0, MODE_EMA, InpEMAPrice);
   handleSlowEMA = iMA(g_symbol, InpTimeframe, InpSlowEMA, 0, MODE_EMA, InpEMAPrice);

   if(handleFastEMA == INVALID_HANDLE || handleSlowEMA == INVALID_HANDLE)
     {
      Print("ERROR: Failed to create EMA indicators. Fast=", handleFastEMA, " Slow=", handleSlowEMA);
      return(INIT_FAILED);
     }

   Print("Gold Scalp EA v1.10 initialized on ", g_symbol,
         " | TF=", EnumToString(InpTimeframe),
         " | SL=", InpStopLoss, " pts | TP=", InpTakeProfit, " pts | Lot=", InpLotSize);
   Print("EMA Fast=", InpFastEMA, " | EMA Slow=", InpSlowEMA,
         " | Max Spread=", InpMaxSpread, " pts",
         " | SignalValidBars=", InpSignalValidBars,
         " | ClosedBarConfirm=", InpUseClosedBarConfirm);

   return(INIT_SUCCEEDED);
  }

//+------------------------------------------------------------------+
//| Expert deinitialization                                           |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(handleFastEMA != INVALID_HANDLE) IndicatorRelease(handleFastEMA);
   if(handleSlowEMA != INVALID_HANDLE) IndicatorRelease(handleSlowEMA);
   Print("Gold Scalp EA removed. Reason: ", reason);
  }

//+------------------------------------------------------------------+
//| Within trading session?                                           |
//+------------------------------------------------------------------+
bool IsWithinSession()
  {
   if(!InpUseSessionFilter) return true;

   MqlDateTime dt;
   TimeToStruct(TimeGMT(), dt);
   int hour = dt.hour;
   return (hour >= InpSessionStart && hour < InpSessionEnd);
  }

//+------------------------------------------------------------------+
//| Spread check                                                      |
//+------------------------------------------------------------------+
bool IsSpreadAcceptable()
  {
   if(InpMaxSpread == 0) return true;

   long spread = SymbolInfoInteger(g_symbol, SYMBOL_SPREAD);
   if(spread > InpMaxSpread)
     {
      static datetime lastSpreadLog = 0;
      if(InpVerboseLogging && TimeCurrent() - lastSpreadLog > 30)
        {
         Print("Spread too high: ", spread, " > ", InpMaxSpread, " pts. Pending signal will retry.");
         lastSpreadLog = TimeCurrent();
        }
      return false;
     }
   return true;
  }

//+------------------------------------------------------------------+
//| Already have an open position from this EA?                       |
//+------------------------------------------------------------------+
bool HasOpenPosition()
  {
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetInteger(POSITION_MAGIC) == InpMagicNumber &&
         PositionGetString(POSITION_SYMBOL)  == g_symbol)
         return true;
     }
   return false;
  }

//+------------------------------------------------------------------+
//| Read 3 EMA values: 2 bars back, 1 bar back (closed), forming      |
//| Returns false on failure.                                         |
//| Note: arrays are non-series, so index 0 = oldest.                 |
//+------------------------------------------------------------------+
bool ReadEMAs(double &f2, double &f1, double &f0,
              double &s2, double &s1, double &s0)
  {
   double fb[3], sb[3];
   if(CopyBuffer(handleFastEMA, 0, 0, 3, fb) != 3) return false;
   if(CopyBuffer(handleSlowEMA, 0, 0, 3, sb) != 3) return false;
   f2 = fb[0]; f1 = fb[1]; f0 = fb[2];
   s2 = sb[0]; s1 = sb[1]; s0 = sb[2];
   return true;
  }

//+------------------------------------------------------------------+
//| Detect a fresh crossover (immediate or just-closed bar).          |
//| Returns +1, -1, 0.                                                |
//+------------------------------------------------------------------+
int DetectFreshCross()
  {
   double f2, f1, f0, s2, s1, s0;
   if(!ReadEMAs(f2, f1, f0, s2, s1, s0)) return 0;

   // Immediate cross on the current forming bar (vs just-closed bar)
   bool bullForming = (f1 <= s1) && (f0 >  s0);
   bool bearForming = (f1 >= s1) && (f0 <  s0);

   // Closed-bar confirmation: cross at the close of the previous bar
   bool bullClosed  = InpUseClosedBarConfirm && (f2 <= s2) && (f1 > s1);
   bool bearClosed  = InpUseClosedBarConfirm && (f2 >= s2) && (f1 < s1);

   if(bullForming || bullClosed) return  1;
   if(bearForming || bearClosed) return -1;
   return 0;
  }

//+------------------------------------------------------------------+
//| Get the active tradeable signal, applying persistence/expiry.    |
//+------------------------------------------------------------------+
int GetActiveSignal()
  {
   datetime curBarTime = (datetime)SeriesInfoInteger(g_symbol, InpTimeframe, SERIES_LASTBAR_DATE);
   int      periodSec  = PeriodSeconds(InpTimeframe);

   // 1) Detect a brand-new cross
   int fresh = DetectFreshCross();
   if(fresh != 0)
     {
      // If the direction or originating bar differs from the pending one, treat as a new signal
      if(g_pendingDir != fresh || g_pendingBarTime == 0)
        {
         g_pendingDir     = fresh;
         g_pendingBarTime = curBarTime;
         if(InpVerboseLogging)
            Print("New ", (fresh==1?"BULL":"BEAR"),
                  " cross detected at bar ", TimeToString(curBarTime, TIME_DATE|TIME_MINUTES));
        }
     }

   // 2) No pending signal -> nothing to do
   if(g_pendingDir == 0) return 0;

   // 3) Already traded this exact signal -> skip until a new cross appears
   if(g_tradedDir == g_pendingDir && g_tradedBarTime == g_pendingBarTime)
      return 0;

   // 4) Expire if too old
   int barsAge = (int)((curBarTime - g_pendingBarTime) / periodSec);
   if(barsAge > InpSignalValidBars)
     {
      if(InpVerboseLogging)
         Print("Pending ", (g_pendingDir==1?"BULL":"BEAR"),
               " signal expired after ", barsAge, " bars (limit ", InpSignalValidBars, ").");
      g_pendingDir = 0;
      g_pendingBarTime = 0;
      return 0;
     }

   // 5) Verify trend hasn't reversed since the cross
   double f2, f1, f0, s2, s1, s0;
   if(!ReadEMAs(f2, f1, f0, s2, s1, s0)) return 0;

   if(g_pendingDir == 1 && f0 <= s0)
     {
      if(InpVerboseLogging) Print("Pending BULL signal cancelled (fast EMA fell back below slow).");
      g_pendingDir = 0; g_pendingBarTime = 0; return 0;
     }
   if(g_pendingDir == -1 && f0 >= s0)
     {
      if(InpVerboseLogging) Print("Pending BEAR signal cancelled (fast EMA rose back above slow).");
      g_pendingDir = 0; g_pendingBarTime = 0; return 0;
     }

   return g_pendingDir;
  }

//+------------------------------------------------------------------+
//| Buy                                                               |
//+------------------------------------------------------------------+
bool ExecuteBuy()
  {
   double ask = SymbolInfoDouble(g_symbol, SYMBOL_ASK);
   double sl  = NormalizeDouble(ask - InpStopLoss   * g_point, g_digits);
   double tp  = NormalizeDouble(ask + InpTakeProfit * g_point, g_digits);

   if(trade.Buy(InpLotSize, g_symbol, ask, sl, tp, "GoldScalp BUY"))
     {
      Print("BUY executed at ", DoubleToString(ask, g_digits),
            " | SL=", DoubleToString(sl, g_digits),
            " | TP=", DoubleToString(tp, g_digits));
      return true;
     }
   Print("BUY FAILED: Error=", GetLastError(),
         " RetCode=", trade.ResultRetcode(),
         " Comment=", trade.ResultComment());
   return false;
  }

//+------------------------------------------------------------------+
//| Sell                                                              |
//+------------------------------------------------------------------+
bool ExecuteSell()
  {
   double bid = SymbolInfoDouble(g_symbol, SYMBOL_BID);
   double sl  = NormalizeDouble(bid + InpStopLoss   * g_point, g_digits);
   double tp  = NormalizeDouble(bid - InpTakeProfit * g_point, g_digits);

   if(trade.Sell(InpLotSize, g_symbol, bid, sl, tp, "GoldScalp SELL"))
     {
      Print("SELL executed at ", DoubleToString(bid, g_digits),
            " | SL=", DoubleToString(sl, g_digits),
            " | TP=", DoubleToString(tp, g_digits));
      return true;
     }
   Print("SELL FAILED: Error=", GetLastError(),
         " RetCode=", trade.ResultRetcode(),
         " Comment=", trade.ResultComment());
   return false;
  }

//+------------------------------------------------------------------+
//| OnTick                                                            |
//+------------------------------------------------------------------+
void OnTick()
  {
   // Always update the pending signal state so we don't lose new crosses
   int signal = GetActiveSignal();

   if(signal == 0)
      return;

   // -- Filters: if blocked, KEEP the pending signal alive for the next tick --
   if(!IsWithinSession()) return;
   if(HasOpenPosition())  return;
   if(!IsSpreadAcceptable()) return;

   // Try to enter
   bool ok = false;
   if(signal == 1)       ok = ExecuteBuy();
   else if(signal == -1) ok = ExecuteSell();

   if(ok)
     {
      // Mark this cross as traded so we don't enter again on the same one
      g_tradedDir     = g_pendingDir;
      g_tradedBarTime = g_pendingBarTime;
      g_pendingDir    = 0;
      g_pendingBarTime= 0;
     }
  }
//+------------------------------------------------------------------+
