//+------------------------------------------------------------------+
//|                                             RobotRecon_v1.mq5    |
//|  Behavioral reconstruction ("black-box clone") of the "Janus      |
//|  Zone" XAUUSD H1 multi-engine EA, built purely from observed      |
//|  backtest behaviour (ReportTester-10013782435, 2024-2025,        |
//|  612 trades, 7 engines, $100 -> $3,332.61, PF 2.28).              |
//|                                                                   |
//|  Round 1 model. Confirmed rules are implemented exactly;         |
//|  rules marked [UNVERIFIED] are best-guess and will be tuned in    |
//|  round 2 by trade-by-trade comparison against the original.       |
//|  For personal use.                                               |
//+------------------------------------------------------------------+
#property copyright "RobotRecon"
#property version   "1.00"
#property description "Janus Zone behavioral clone v1 - XAUUSD H1, 7 engines"

#include <Trade\Trade.mqh>

//================== GENERAL (mirrors original inputs) ==============
input group "=== GENERAL ==="
input string InpSetupNote        = "XAUUSD H1";
input long   InpMagicBase        = 90909090;   // magic base (engine n -> base+n)
input string InpTradeComment     = "Janus";
input group "=== MONEY MANAGEMENT ==="
input int    InpLotMode          = 0;          // 0=fixed (observed: all 612 trades = 0.01)
input double InpFixedLot         = 0.01;
input int    InpMaxPosPerStrategy= 2;          // observed: S-2 opens pairs
input int    InpMaxPositionsTotal= 20;
input int    InpMaxPerDirection  = 6;
input double InpNetExpo_MaxLotsDir = 0.08;

input group "=== ENGINE SWITCHES (all ON in the observed test) ==="
input bool   Eng1_Enable = true;   // S-1 H1 momentum scalp
input bool   Eng2_Enable = true;   // S-2 extreme-touch pairs (zone fade)
input bool   Eng3_Enable = true;   // S-3 H1 bar-open, TP=38 engine
input bool   Eng4_Enable = true;   // S-4 M12 NY-session engine
input bool   Eng5_Enable = true;   // S-5 buy-only trend runner
input bool   Eng6_Enable = true;   // S-6 M30 low-vol breakout
input bool   Eng7_Enable = true;   // S-7 session momentum (hours 5-8,10-12)

input group "=== S-1 momentum scalp (orig: 21 trades) ==="
input double S1_BodyATRmin   = 0.70;  // min prior-bar body / ATR14 [UNVERIFIED filter]
input double S1_SL_ATR       = 0.80;  // observed SL = 0.80 x ATR14
input double S1_TP_of_SL     = 0.77;  // observed TP = 0.77 x SL

input group "=== S-2 extreme-touch pairs (orig: 237 trades) ==="
input int    S2_LookbackBars = 12;    // prior-N-H1-bar extreme touch (12h window, 86% match)
input double S2_SL_ATR       = 2.32;  // observed SL = 2.32 x ATR14 at entry
input double S2_TP_of_SL     = 1.63;  // observed TP = 1.63 x SL
input double S2_ATRmaxPct    = 0.60;  // only trades when ATR low (median pct 0.38)
input double S2_BELock       = 0.50;  // lock +0.50 once +1.0 in profit (exit cluster +0/+1)
input double S2_TrailStart   = 2.00;  // start trailing ...
input double S2_TrailDist    = 1.50;  // ... at this distance (exit cluster +5)

input group "=== S-3 bar-open engine (orig: 73 trades) ==="
input double S3_SL           = 16.2;  // observed SL ~16.05-16.4
input double S3_TP           = 38.0;   // observed TP = EXACTLY 38.00 (72/73)
input int    S3_MAperiod     = 50;    // [UNVERIFIED direction rule: trend side of MA]

input group "=== S-4 M12 NY engine (orig: 21 trades) ==="
input double S4_SL           = 19.0;  // observed SL ~11-19 (zone based)
input double S4_TP           = 15.0;  // observed TP ~15 (zone based)
input int    S4_HourFrom     = 14;    // entries 14:00-17:00 broker time
input int    S4_HourTo       = 17;

input group "=== S-5 buy-only trend runner (orig: 70 trades) ==="
input int    S5_BreakoutBars = 20;    // entry at break of prior 20-bar high
input int    S5_MAslow       = 200;  // price above MA200 (100% of entries)
input int    S5_MAfast       = 50;    // price above MA50  (98.6% of entries)
input double S5_SL           = 34.0;  // observed SL = 34.00
input double S5_TP           = 119.0; // observed TP ~ 118.8 (=3.5 x SL)
input double S5_TrailStart   = 50.0;  // trail after +50 (exits at 53..119)
input double S5_TrailDist    = 20.0;

input group "=== S-6 M30 low-vol breakout (orig: 52 trades) ==="
input int    S6_LookbackM30  = 24;    // breakout of prior 24 M30 bars [UNVERIFIED]
input double S6_ATRmaxPct    = 0.40;  // only in quiet regime (median pct 0.23)
input double S6_SL_ATR       = 1.26;  // observed SL = 1.26 x ATR14
input double S6_TP_of_SL     = 4.0;   // observed TP = 4 x SL

input group "=== S-7 session momentum (orig: 138 trades) ==="
input string S7_Hours        = "5,6,7,8,10,11,12"; // observed entry hours only
input double S7_SL           = 31.50;  // observed SL = EXACTLY 31.50 (138/138)
input double S7_TP           = 12.00;  // observed TP = EXACTLY 12.00 (138/138)
input bool   S7_UseVWAP      = true;   // buy only above / sell only below running VWAP

//================== GLOBALS ========================================
CTrade  trade;
int     hATR14 = INVALID_HANDLE;
int     hMA50  = INVALID_HANDLE;
int     hMA200 = INVALID_HANDLE;
datetime lastH1 = 0, lastM30 = 0, lastM12 = 0;
double  g_last12hHigh = 0, g_last12hLow = 0;   // S-2 zone watermark
double  g_last20High  = 0;                    // S-5 watermark
double  g_lastM30Hi = 0, g_lastM30Lo = 0;     // S-6 watermark
bool    g_s2BuyZoneUsed = false, g_s2SellZoneUsed = false;

//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(InpMagicBase);
   trade.SetDeviationInPoints(20);
   hATR14 = iATR(_Symbol, PERIOD_H1, 14);
   hMA50  = iMA(_Symbol, PERIOD_H1, S5_MAfast, 0, MODE_SMA, PRICE_CLOSE);
   hMA200 = iMA(_Symbol, PERIOD_H1, S5_MAslow, 0, MODE_SMA, PRICE_CLOSE);
   if(hATR14==INVALID_HANDLE || hMA50==INVALID_HANDLE || hMA200==INVALID_HANDLE)
      return INIT_FAILED;
   return INIT_SUCCEEDED;
}
void OnDeinit(const int reason) {}

//================== helpers =========================================
double ATR14(int shift = 1)
{
   double b[]; if(CopyBuffer(hATR14, 0, shift, 1, b) != 1) return 0;
   return b[0];
}
double MA(int handle, int shift = 1)
{
   double b[]; if(CopyBuffer(handle, 0, shift, 1, b) != 1) return 0;
   return b[0];
}
double ATRpct(double cur) // percentile of current ATR vs last 500 bars
{
   double b[]; if(CopyBuffer(hATR14, 0, 1, 500, b) != 500) return 0.5;
   int below = 0;
   for(int i = 0; i < 500; i++) if(b[i] < cur) below++;
   return (double)below / 500.0;
}
bool IsNewBar(ENUM_TIMEFRAMES tf, datetime &memo)
{
   datetime t = iTime(_Symbol, tf, 0);
   if(t != memo) { memo = t; return true; }
   return false;
}
double RunningDayVWAP() // running session VWAP from M30 bars of current day
{
   datetime d0 = iTime(_Symbol, PERIOD_D1, 0);
   MqlRates r[];
   int n = CopyRates(_Symbol, PERIOD_M30, d0, TimeCurrent(), r);
   if(n <= 0) return 0;
   double pv = 0, vv = 0;
   for(int i = 0; i < n; i++)
   {
      double tp = (r[i].high + r[i].low + r[i].close) / 3.0;
      double vol = MathMax((double)r[i].tick_volume, 1.0);
      pv += tp * vol; vv += vol;
   }
   return (vv > 0) ? pv / vv : 0;
}
bool HourInList(int h, string list)
{
   string parts[]; int k = StringSplit(list, ',', parts);
   for(int i = 0; i < k; i++) if((int)StringToInteger(parts[i]) == h) return true;
   return false;
}

//--- position accounting -------------------------------------------
int CountEngine(int engine)               // open positions of one engine
{
   long mg = InpMagicBase + engine;
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) == mg) c++;
   }
   return c;
}
int CountDirection(long dirtype)           // buy=POSITION_TYPE_BUY
{
   int c = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_TYPE) == dirtype) c++;
   }
   return c;
}
double LotsDirection(long dirtype)
{
   double v = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_TYPE) == dirtype) v += PositionGetDouble(POSITION_VOLUME);
   }
   return v;
}
bool CanOpen(int engine, bool isBuy)
{
   if(CountEngine(engine) >= InpMaxPosPerStrategy)  return false;
   if(CountEngine(0) + 0 >= InpMaxPositionsTotal)   return false; // engine totals
   int total = 0;
   for(int e = 1; e <= 7; e++) total += CountEngine(e);
   if(total >= InpMaxPositionsTotal)                return false;
   long dir = isBuy ? POSITION_TYPE_BUY : POSITION_TYPE_SELL;
   if(CountDirection(dir) >= InpMaxPerDirection)    return false;
   if(LotsDirection(dir) + InpFixedLot > InpNetExpo_MaxLotsDir + 1e-9) return false;
   return true;
}
bool OpenTrade(int engine, bool isBuy, double sl, double tp, string cm)
{
   if(!CanOpen(engine, isBuy)) return false;
   trade.SetExpertMagicNumber(InpMagicBase + engine);
   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   double px  = isBuy ? ask : bid;
   sl = NormalizeDouble(isBuy ? px - sl : px + sl, _Digits);
   tp = NormalizeDouble(isBuy ? px + tp : px - tp, _Digits);
   string cmt = InpTradeComment + " S-" + (string)engine + (isBuy ? " B" : " S");
   if(cm != "") cmt = InpTradeComment + " " + cm;
   bool ok = isBuy ? trade.Buy(InpFixedLot, _Symbol, 0, sl, tp, cmt)
                   : trade.Sell(InpFixedLot, _Symbol, 0, sl, tp, cmt);
   return ok;
}

//================== TRAILING =======================================
void ManageTrailing()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong tk = PositionGetTicket(i);
      if(tk == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      long   mg  = PositionGetInteger(POSITION_MAGIC);
      long   typ = PositionGetInteger(POSITION_TYPE);
      double op  = PositionGetDouble(POSITION_PRICE_OPEN);
      double sl  = PositionGetDouble(POSITION_SL);
      double tp  = PositionGetDouble(POSITION_TP);
      double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      int    eng = (int)(mg - InpMagicBase);
      double profit$ = (typ == POSITION_TYPE_BUY) ? bid - op : op - ask;

      double newSL = 0;
      if(eng == 2 && Eng2_Enable)                    // S-2 aggressive lock
      {
         if(profit$ >= S2_TrailStart)
            newSL = (typ == POSITION_TYPE_BUY) ? bid - S2_TrailDist : ask + S2_TrailDist;
         else if(profit$ >= 1.0)
            newSL = (typ == POSITION_TYPE_BUY) ? op + S2_BELock : op - S2_BELock;
      }
      else if(eng == 5 && Eng5_Enable)                // S-5 runner trail
      {
         if(profit$ >= S5_TrailStart)
            newSL = (typ == POSITION_TYPE_BUY) ? bid - S5_TrailDist : ask + S5_TrailDist;
      }
      if(newSL <= 0) continue;
      newSL = NormalizeDouble(newSL, _Digits);
      bool better = (typ == POSITION_TYPE_BUY) ? (sl == 0 || newSL > sl) : (sl == 0 || newSL < sl);
      if(better) trade.PositionModify(tk, newSL, tp);
   }
}

//================== ENGINES ========================================
void Engine1_Scalp() // confirmed: H1 bar open, dir = prior candle dir (21/21)
{
   double o1 = iOpen(_Symbol, PERIOD_H1, 1), c1 = iClose(_Symbol, PERIOD_H1, 1);
   double atr = ATR14(1);
   if(atr <= 0) return;
   double body = MathAbs(c1 - o1);
   if(body < S1_BodyATRmin * atr) return;            // [UNVERIFIED strength filter]
   bool isBuy = c1 > o1;
   double sl = S1_SL_ATR * atr, tp = S1_TP_of_SL * sl;
   OpenTrade(1, isBuy, sl, tp, "");
}

void Engine2_ZonePairs() // confirmed: touch of prior-12h extreme, pairs, low ATR
{
   MqlTick tk; if(!SymbolInfoTick(_Symbol, tk)) return;
   double atr = ATR14(1);
   if(atr <= 0) return;
   if(ATRpct(atr) > S2_ATRmaxPct) return;             // quiet regime only
   int h = TimeCurrent() / 3600 % 24;                 // broker hour
   if(h < 1 || h > 22) return;

   int hiIdx = iHighest(_Symbol, PERIOD_H1, MODE_HIGH, S2_LookbackBars, 1);
   int loIdx = iLowest(_Symbol, PERIOD_H1, MODE_LOW, S2_LookbackBars, 1);
   if(hiIdx < 0 || loIdx < 0) return;
   double hi = iHigh(_Symbol, PERIOD_H1, hiIdx);
   double lo = iLow(_Symbol, PERIOD_H1, loIdx);

   double sl = S2_SL_ATR * atr, tp = S2_TP_of_SL * sl;
   // BUY: tick at/above prior 12h high, zone not yet used
   if(!g_s2BuyZoneUsed && tk.bid >= hi - 0.01)
   {
      if(OpenTrade(2, true, sl, tp, "")) { OpenTrade(2, true, sl, tp, ""); g_s2BuyZoneUsed = true; }
   }
   // SELL: tick at/below prior 12h low
   if(!g_s2SellZoneUsed && tk.bid <= lo + 0.01)
   {
      if(OpenTrade(2, false, sl, tp, "")) { OpenTrade(2, false, sl, tp, ""); g_s2SellZoneUsed = true; }
   }
   // re-arm zone when a NEW extreme beyond the traded one forms
   if(g_s2BuyZoneUsed  && hi > g_last12hHigh + 0.01)  g_s2BuyZoneUsed  = false;
   if(g_s2SellZoneUsed && lo < g_last12hLow  - 0.01)  g_s2SellZoneUsed = false;
   g_last12hHigh = hi; g_last12hLow = lo;
}

void Engine3_BarOpen() // confirmed: bar open, SL~16.2, TP=38; dir [UNVERIFIED]
{
   double ma = MA(hMA50, 1), c1 = iClose(_Symbol, PERIOD_H1, 1);
   if(ma <= 0) return;
   bool isBuy = c1 > ma;                               // trend side of MA50
   OpenTrade(3, isBuy, S3_SL, S3_TP, "");
}

void Engine4_M12_NY() // confirmed: M12 opens, hours 14-17; dir [UNVERIFIED]
{
   MqlDateTime dt; TimeToStruct(TimeCurrent(), dt);
   if(dt.hour < S4_HourFrom || dt.hour > S4_HourTo) return;
   int hiIdx = iHighest(_Symbol, PERIOD_H1, MODE_HIGH, 24, 1);
   int loIdx = iLowest(_Symbol, PERIOD_H1, MODE_LOW, 24, 1);
   double hi = iHigh(_Symbol, PERIOD_H1, hiIdx), lo = iLow(_Symbol, PERIOD_H1, loIdx);
   double c1 = iClose(_Symbol, PERIOD_H1, 1);
   bool isBuy = (c1 - lo) < (hi - c1);                  // nearer the low -> buy [UNVERIFIED]
   OpenTrade(4, isBuy, S4_SL, S4_TP, "");
}

void Engine5_TrendRunner() // confirmed: BUY-only, break of 20-bar high, MA50/200 filter
{
   MqlTick tk; if(!SymbolInfoTick(_Symbol, tk)) return;
   double ma50 = MA(hMA50, 1), ma200 = MA(hMA200, 1), c1 = iClose(_Symbol, PERIOD_H1, 1);
   if(ma50 <= 0 || ma200 <= 0) return;
   if(c1 <= ma50 || c1 <= ma200) return;               // uptrend filter
   int hiIdx = iHighest(_Symbol, PERIOD_H1, MODE_HIGH, S5_BreakoutBars, 1);
   if(hiIdx < 0) return;
   double hi = iHigh(_Symbol, PERIOD_H1, hiIdx);
   if(tk.bid > hi) OpenTrade(5, true, S5_SL, S5_TP, "");
}

void Engine6_M30Breakout() // confirmed: M30 opens, quiet regime, TP=4xSL; dir [UNVERIFIED]
{
   double atr = ATR14(1);
   if(atr <= 0) return;
   if(ATRpct(atr) > S6_ATRmaxPct) return;              // very quiet regime
   int hiIdx = iHighest(_Symbol, PERIOD_M30, MODE_HIGH, S6_LookbackM30, 1);
   int loIdx = iLowest(_Symbol, PERIOD_M30, MODE_LOW, S6_LookbackM30, 1);
   if(hiIdx < 0 || loIdx < 0) return;
   double hi = iHigh(_Symbol, PERIOD_M30, hiIdx), lo = iLow(_Symbol, PERIOD_M30, loIdx);
   double c1 = iClose(_Symbol, PERIOD_M30, 1);
   if(c1 > hi)      OpenTrade(6, true,  S6_SL_ATR * atr, S6_TP_of_SL * S6_SL_ATR * atr, "");
   else if(c1 < lo) OpenTrade(6, false, S6_SL_ATR * atr, S6_TP_of_SL * S6_SL_ATR * atr, "");
}

void Engine7_Session() // confirmed: bar opens, hours 5-8/10-12, dir=prior bar (97%), VWAP side
{
   MqlDateTime dt; TimeToStruct(TimeCurrent(), dt);
   if(!HourInList(dt.hour, S7_Hours)) return;
   double o1 = iOpen(_Symbol, PERIOD_H1, 1), c1 = iClose(_Symbol, PERIOD_H1, 1);
   bool priorBull = c1 > o1;
   bool isBuy = priorBull;
   if(S7_UseVWAP)
   {
      double vw = RunningDayVWAP();
      if(vw > 0)
      {
         double px = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         if(isBuy  && px < vw) return;                 // buys stay above VWAP
         if(!isBuy && px > vw) return;                 // sells stay below VWAP
      }
   }
   OpenTrade(7, isBuy, S7_SL, S7_TP, "");
}

//================== MAIN ===========================================
void OnTick()
{
   ManageTrailing();

   bool newH1  = IsNewBar(PERIOD_H1,  lastH1);
   bool newM30 = IsNewBar(PERIOD_M30, lastM30);
   bool newM12 = IsNewBar(PERIOD_M12, lastM12);

   if(newH1)
   {
      if(Eng1_Enable) Engine1_Scalp();
      if(Eng3_Enable) Engine3_BarOpen();
      if(Eng7_Enable) Engine7_Session();
   }
   if(newM30 && Eng6_Enable) Engine6_M30Breakout();
   if(newM12 && Eng4_Enable) Engine4_M12_NY();

   if(Eng2_Enable) Engine2_ZonePairs();   // tick-driven zone touch
   if(Eng5_Enable) Engine5_TrendRunner(); // tick-driven 20-bar-high break
}
//+------------------------------------------------------------------+
