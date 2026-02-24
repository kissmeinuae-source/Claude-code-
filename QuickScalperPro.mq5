//+------------------------------------------------------------------+
//|                                             QuickScalperPro.mq5  |
//|                     XAUUSDc Dynamic Target Gold Scalper            |
//|                         Exness Cents Account - M5 Chart           |
//+------------------------------------------------------------------+
#property copyright   "QuickScalperPro"
#property version     "1.00"
#property description "XAUUSDc Dynamic Profit Target Scalper - Never Stops Printing"

//--- Includes
#include <Trade\Trade.mqh>
#include <Trade\PositionInfo.mqh>

//+------------------------------------------------------------------+
//| Enums                                                            |
//+------------------------------------------------------------------+
enum ENUM_EA_MODE
  {
   MODE_HUNTING  = 0,  // Scanning for signals
   MODE_TRADING  = 1,  // Cycle open, monitoring profit
   MODE_BOOKED   = 2,  // Just closed, restarting
   MODE_SLEEPING = 3   // Dead zone or protection halt
  };

enum ENUM_SESSION_POWER
  {
   SESSION_OFF       = 0,
   SESSION_REDUCED   = 1,
   SESSION_FULL      = 2,
   SESSION_MAX_AGGRO = 3
  };

enum ENUM_SIGNAL
  {
   SIGNAL_NONE = 0,
   SIGNAL_BUY  = 1,
   SIGNAL_SELL = 2
  };

//+------------------------------------------------------------------+
//| Input Parameters                                                 |
//+------------------------------------------------------------------+
input group "=== CORE SETTINGS ==="
input int      InpMagicNumber       = 20250224;   // Magic Number
input int      InpTradesPerCycle    = 5;           // Trades per cycle
input string   InpSymbol            = "";          // Symbol override (blank = chart)

input group "=== LOT SIZING ==="
input double   InpLotDivisor        = 200000.0;   // Balance / this = base lot
input double   InpMinLot            = 0.01;        // Minimum lot
input double   InpMaxRiskPct        = 10.0;        // Max risk % of balance per cycle

input group "=== SIGNAL ENGINE ==="
input int      InpEMA_Fast          = 8;           // EMA Fast period
input int      InpEMA_Slow          = 21;          // EMA Slow period
input int      InpEMA_Trend         = 50;          // EMA Trend period (M15)
input int      InpRSI_Period        = 14;          // RSI period
input double   InpRSI_BuyBelow     = 45.0;        // RSI buy below
input double   InpRSI_SellAbove    = 55.0;        // RSI sell above
input int      InpATR_Period        = 14;          // ATR period
input double   InpSL_ATR_Multi     = 1.5;         // SL = ATR x this

input group "=== DYNAMIC PROFIT TARGET ==="
input double   InpBaseTargetPct     = 0.3;         // Base target % of balance
input double   InpTargetGrowMulti   = 1.2;         // Multiply target by this after each win
input double   InpMaxTargetPct      = 3.0;         // Maximum target % cap

input group "=== COMPOUNDING ==="
input double   InpLotBoostMulti     = 1.3;         // Lot multiplier after streak wins
input int      InpWinStreakForBoost  = 3;           // Consecutive wins needed for lot boost

input group "=== PROTECTION ==="
input double   InpDailyLossLimit    = 5.0;         // Daily loss limit %
input double   InpMinMarginLevel    = 400.0;       // Minimum margin level %
input int      InpMaxSpread         = 150;         // Max spread in points (gold is wide)
input double   InpBreakevenPips     = 2.0;         // Breakeven trigger (price units for gold)
input int      InpFridayCloseHour   = 18;          // Friday close hour GMT
input double   InpNewsATR_Multi     = 3.0;         // News pause: ATR spike multiplier
input int      InpNewsPauseBars     = 8;           // Bars to pause after news spike

//+------------------------------------------------------------------+
//| Global Variables                                                 |
//+------------------------------------------------------------------+
CTrade         trade;
CPositionInfo  posInfo;

//--- Symbol info
string         g_symbol;
double         g_point;
double         g_tickSize;
int            g_digits;
double         g_lotStep;
double         g_lotMin;
double         g_lotMax;
double         g_tickValue;

//--- Indicator handles M5
int            h_emaFast_M5;
int            h_emaSlow_M5;
int            h_rsi_M5;
int            h_atr_M5;

//--- Indicator handles M15
int            h_emaTrend_M15;
int            h_emaFast_M15;
int            h_rsi_M15;
int            h_atr_M15;

//--- EA State
ENUM_EA_MODE   g_mode;
ENUM_SESSION_POWER g_sessionPower;
int            g_winStreak;
int            g_totalWins;
int            g_totalLosses;
double         g_currentLot;
double         g_dayOpenEquity;
double         g_todayPL;
int            g_openTradeCount;
double         g_liveProfit;
double         g_currentTargetPct;
bool           g_dailyLimitHit;
bool           g_fridayShutdown;
datetime       g_lastBarTime_M5;
int            g_newsPauseBarsLeft;
double         g_avgATR;
int            g_cycleCount;
datetime       g_lastTradeDay;
double         g_cycleOpenEquity;  // equity snapshot when cycle opened

//--- Dashboard
string         g_dashPrefix = "QSP_";

//+------------------------------------------------------------------+
//| Detect best fill policy for this broker/symbol                   |
//+------------------------------------------------------------------+
ENUM_ORDER_TYPE_FILLING DetectFillPolicy()
  {
   long fillMode = 0;
   SymbolInfoInteger(g_symbol, SYMBOL_FILLING_MODE, fillMode);

   if((fillMode & SYMBOL_FILLING_FOK) != 0)
      return ORDER_FILLING_FOK;
   if((fillMode & SYMBOL_FILLING_IOC) != 0)
      return ORDER_FILLING_IOC;

   return ORDER_FILLING_RETURN;
  }

//+------------------------------------------------------------------+
//| Expert initialization                                            |
//+------------------------------------------------------------------+
int OnInit()
  {
//--- Symbol setup
   g_symbol = (InpSymbol == "") ? _Symbol : InpSymbol;
   g_point    = SymbolInfoDouble(g_symbol, SYMBOL_POINT);
   g_tickSize = SymbolInfoDouble(g_symbol, SYMBOL_TRADE_TICK_SIZE);
   g_digits   = (int)SymbolInfoInteger(g_symbol, SYMBOL_DIGITS);
   g_lotStep  = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_STEP);
   g_lotMin   = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MIN);
   g_lotMax   = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MAX);
   g_tickValue = SymbolInfoDouble(g_symbol, SYMBOL_TRADE_TICK_VALUE);

   if(g_point == 0)
     {
      Print("ERROR: Symbol ", g_symbol, " not found or point is zero");
      return INIT_FAILED;
     }

//--- Create indicator handles M5
   h_emaFast_M5 = iMA(g_symbol, PERIOD_M5, InpEMA_Fast, 0, MODE_EMA, PRICE_CLOSE);
   h_emaSlow_M5 = iMA(g_symbol, PERIOD_M5, InpEMA_Slow, 0, MODE_EMA, PRICE_CLOSE);
   h_rsi_M5     = iRSI(g_symbol, PERIOD_M5, InpRSI_Period, PRICE_CLOSE);
   h_atr_M5     = iATR(g_symbol, PERIOD_M5, InpATR_Period);

//--- Create indicator handles M15
   h_emaTrend_M15 = iMA(g_symbol, PERIOD_M15, InpEMA_Trend, 0, MODE_EMA, PRICE_CLOSE);
   h_emaFast_M15  = iMA(g_symbol, PERIOD_M15, InpEMA_Fast, 0, MODE_EMA, PRICE_CLOSE);
   h_rsi_M15      = iRSI(g_symbol, PERIOD_M15, InpRSI_Period, PRICE_CLOSE);
   h_atr_M15      = iATR(g_symbol, PERIOD_M15, InpATR_Period);

//--- Validate all handles
   if(h_emaFast_M5 == INVALID_HANDLE || h_emaSlow_M5 == INVALID_HANDLE ||
      h_rsi_M5 == INVALID_HANDLE || h_atr_M5 == INVALID_HANDLE ||
      h_emaTrend_M15 == INVALID_HANDLE || h_emaFast_M15 == INVALID_HANDLE ||
      h_rsi_M15 == INVALID_HANDLE || h_atr_M15 == INVALID_HANDLE)
     {
      Print("ERROR: Failed to create one or more indicator handles");
      return INIT_FAILED;
     }

//--- Trade setup
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(30);
   trade.SetTypeFilling(DetectFillPolicy());

//--- Initialize state
   g_mode             = MODE_HUNTING;
   g_winStreak        = 0;
   g_totalWins        = 0;
   g_totalLosses      = 0;
   g_currentLot       = InpMinLot;
   g_dayOpenEquity    = AccountInfoDouble(ACCOUNT_EQUITY);
   g_todayPL          = 0;
   g_openTradeCount   = 0;
   g_liveProfit       = 0;
   g_currentTargetPct = InpBaseTargetPct;
   g_dailyLimitHit    = false;
   g_fridayShutdown   = false;
   g_lastBarTime_M5   = 0;
   g_newsPauseBarsLeft = 0;
   g_avgATR           = 0;
   g_cycleCount       = 0;
   g_lastTradeDay     = 0;
   g_cycleOpenEquity  = 0;

//--- Rebuild from open positions on restart
   RebuildStateFromPositions();

//--- Calculate initial lot
   RecalcLot();

   Print("QuickScalperPro initialized on ", g_symbol);
   Print("Point=", g_point, " TickSize=", g_tickSize, " Digits=", g_digits,
         " LotStep=", g_lotStep, " LotMin=", g_lotMin);
   Print("BaseLot=", g_currentLot, " DayEquity=", g_dayOpenEquity,
         " Target=", g_currentTargetPct, "%");
   Print("FillPolicy=", EnumToString(DetectFillPolicy()));

   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
//| Expert deinitialization                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
   if(h_emaFast_M5 != INVALID_HANDLE)   IndicatorRelease(h_emaFast_M5);
   if(h_emaSlow_M5 != INVALID_HANDLE)   IndicatorRelease(h_emaSlow_M5);
   if(h_rsi_M5 != INVALID_HANDLE)       IndicatorRelease(h_rsi_M5);
   if(h_atr_M5 != INVALID_HANDLE)       IndicatorRelease(h_atr_M5);
   if(h_emaTrend_M15 != INVALID_HANDLE) IndicatorRelease(h_emaTrend_M15);
   if(h_emaFast_M15 != INVALID_HANDLE)  IndicatorRelease(h_emaFast_M15);
   if(h_rsi_M15 != INVALID_HANDLE)      IndicatorRelease(h_rsi_M15);
   if(h_atr_M15 != INVALID_HANDLE)      IndicatorRelease(h_atr_M15);

   DashboardRemove();
   Print("QuickScalperPro deinitialized. Reason: ", reason);
  }

//+------------------------------------------------------------------+
//| Expert tick function — MAIN LOOP                                 |
//+------------------------------------------------------------------+
void OnTick()
  {
//--- Refresh tick value each tick (can change for cross pairs)
   g_tickValue = SymbolInfoDouble(g_symbol, SYMBOL_TRADE_TICK_VALUE);

//--- Daily reset
   CheckDailyReset();

//--- Count positions and live PL
   g_openTradeCount = CountPositions();
   g_liveProfit     = TotalProfit();

//--- Breakeven on ALL positions every single tick (including restart survivors)
   ApplyBreakevenAll();

//--- Daily loss limit
   g_todayPL = AccountInfoDouble(ACCOUNT_EQUITY) - g_dayOpenEquity;
   if(!g_dailyLimitHit && g_dayOpenEquity > 0)
     {
      double lossLimit = g_dayOpenEquity * InpDailyLossLimit / 100.0;
      if(g_todayPL <= -lossLimit)
        {
         Print("DAILY LOSS LIMIT HIT: PL=", DoubleToString(g_todayPL, 2),
               " Limit=-", DoubleToString(lossLimit, 2));
         CloseAll("Daily loss limit");
         g_openTradeCount = CountPositions();
         g_dailyLimitHit = true;
         g_mode = MODE_SLEEPING;
        }
     }
   if(g_dailyLimitHit)
     {
      UpdateDashboard();
      return;
     }

//--- Friday shutdown
   MqlDateTime dt;
   TimeToStruct(TimeGMT(), dt);

   if(dt.day_of_week == 5 && dt.hour >= InpFridayCloseHour)
     {
      if(!g_fridayShutdown)
        {
         Print("FRIDAY SHUTDOWN at ", dt.hour, ":", dt.min, " GMT");
         CloseAll("Friday shutdown");
         g_openTradeCount = CountPositions();
         g_fridayShutdown = true;
        }
      g_mode = MODE_SLEEPING;
      UpdateDashboard();
      return;
     }
//--- Reset friday flag on any non-friday day
   if(dt.day_of_week != 5)
      g_fridayShutdown = false;

//--- Session power
   g_sessionPower = GetSessionPower(dt);

//--- Dead zone: still monitor existing trades, but don't open new
   if(g_sessionPower == SESSION_OFF)
     {
      if(g_openTradeCount > 0)
        {
         MonitorProfitAndClose();
        }
      else
        {
         g_mode = MODE_SLEEPING;
        }
      UpdateDashboard();
      return;
     }

//--- News spike pause
   CheckNewsPause();
   if(g_newsPauseBarsLeft > 0)
     {
      if(g_openTradeCount > 0)
         MonitorProfitAndClose();
      UpdateDashboard();
      return;
     }

//--- MAIN STATE MACHINE
   switch(g_mode)
     {
      case MODE_HUNTING:
         HuntForSignal();
         break;

      case MODE_TRADING:
         MonitorProfitAndClose();
         break;

      case MODE_BOOKED:
         //--- Instant restart: immediately go to hunting same tick
         g_mode = MODE_HUNTING;
         HuntForSignal();
         break;

      case MODE_SLEEPING:
         //--- Wake up if conditions are now OK
         if(g_sessionPower != SESSION_OFF && !g_dailyLimitHit && !g_fridayShutdown)
           {
            g_mode = MODE_HUNTING;
            HuntForSignal();
           }
         break;
     }

//--- Safety: if we have open trades, must be in TRADING mode
   g_openTradeCount = CountPositions();
   if(g_openTradeCount > 0 && g_mode != MODE_TRADING)
      g_mode = MODE_TRADING;
//--- If mode is TRADING but no trades, SL must have closed them
   if(g_openTradeCount == 0 && g_mode == MODE_TRADING)
     {
      double cyclePL = AccountInfoDouble(ACCOUNT_EQUITY) - g_cycleOpenEquity;
      OnCycleClosed(cyclePL);
     }

//--- Dashboard every tick
   UpdateDashboard();
  }

//+------------------------------------------------------------------+
//| Daily Reset — streak, target, equity snapshot                    |
//+------------------------------------------------------------------+
void CheckDailyReset()
  {
   MqlDateTime dt;
   TimeCurrent(dt);
   datetime today = StringToTime(IntegerToString(dt.year) + "." +
                                 IntegerToString(dt.mon) + "." +
                                 IntegerToString(dt.day));
   if(today != g_lastTradeDay)
     {
      g_lastTradeDay     = today;
      g_dayOpenEquity    = AccountInfoDouble(ACCOUNT_EQUITY);
      g_todayPL          = 0;
      g_dailyLimitHit    = false;
      g_winStreak        = 0;
      g_currentTargetPct = InpBaseTargetPct;
      g_cycleCount       = 0;
      RecalcLot();
      Print("=== NEW DAY RESET === Equity=", DoubleToString(g_dayOpenEquity, 2),
            " Lot=", DoubleToString(g_currentLot, 2),
            " Target=", DoubleToString(g_currentTargetPct, 2), "%");
     }
  }

//+------------------------------------------------------------------+
//| Session Power — GMT hours                                        |
//+------------------------------------------------------------------+
ENUM_SESSION_POWER GetSessionPower(MqlDateTime &dt)
  {
   int hour = dt.hour;

   // Dead zone 21:00 - 01:00
   if(hour >= 21 || hour < 1)
      return SESSION_OFF;

   // Transition 01:00
   if(hour == 1)
      return SESSION_REDUCED;

   // Asian 02:00 - 07:00
   if(hour >= 2 && hour < 7)
      return SESSION_REDUCED;

   // Transition 07:00
   if(hour == 7)
      return SESSION_REDUCED;

   // London open 08:00 - 09:00 max aggression
   if(hour == 8)
      return SESSION_MAX_AGGRO;

   // London 09:00 - 12:00
   if(hour >= 9 && hour < 12)
      return SESSION_FULL;

   // London-NY overlap 12:00 - 15:00 max aggression
   if(hour >= 12 && hour < 15)
      return SESSION_MAX_AGGRO;

   // NY 15:00 - 17:00
   if(hour >= 15 && hour < 17)
      return SESSION_FULL;

   // Late NY 17:00 - 21:00
   if(hour >= 17 && hour < 21)
      return SESSION_REDUCED;

   return SESSION_OFF;
  }

//+------------------------------------------------------------------+
//| News Spike Detection via ATR                                     |
//+------------------------------------------------------------------+
void CheckNewsPause()
  {
//--- Decrement on new M5 bar
   datetime barTime[];
   if(CopyTime(g_symbol, PERIOD_M5, 0, 1, barTime) == 1)
     {
      if(barTime[0] != g_lastBarTime_M5)
        {
         g_lastBarTime_M5 = barTime[0];
         if(g_newsPauseBarsLeft > 0)
           {
            g_newsPauseBarsLeft--;
            if(g_newsPauseBarsLeft == 0)
               Print("NEWS PAUSE ended, resuming trading");
           }
        }
     }

//--- Check for new spike
   if(g_newsPauseBarsLeft == 0)
     {
      double atrNow = GetIndicatorValue(h_atr_M5, 1);
      double atrAvg = GetATRAverage(h_atr_M5, 20, 2);

      if(atrAvg > 0 && atrNow > atrAvg * InpNewsATR_Multi)
        {
         g_newsPauseBarsLeft = InpNewsPauseBars;
         Print("NEWS SPIKE: ATR=", DoubleToString(atrNow, g_digits),
               " vs Avg=", DoubleToString(atrAvg, g_digits),
               " — Pausing ", InpNewsPauseBars, " bars");
        }
      g_avgATR = atrAvg;
     }
  }

//+------------------------------------------------------------------+
//| Get ATR rolling average                                          |
//+------------------------------------------------------------------+
double GetATRAverage(int handle, int count, int startShift)
  {
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(handle, 0, startShift, count, buf) != count)
      return 0;

   double sum = 0;
   for(int i = 0; i < count; i++)
      sum += buf[i];
   return sum / count;
  }

//+------------------------------------------------------------------+
//| SIGNAL ENGINE — Multi-Timeframe Confirmation                     |
//| M15 trend direction + M5 entry timing                            |
//| EMA crossover + RSI filter + ATR volatility + candle structure   |
//+------------------------------------------------------------------+
ENUM_SIGNAL GetSignal()
  {
//--- ====== M15 TREND FILTER (shift 1 = completed bar) ======
   double emaTrend_M15 = GetIndicatorValue(h_emaTrend_M15, 1);
   double emaFast_M15  = GetIndicatorValue(h_emaFast_M15, 1);
   double rsi_M15      = GetIndicatorValue(h_rsi_M15, 1);

   if(emaTrend_M15 == 0 || emaFast_M15 == 0 || rsi_M15 == 0)
      return SIGNAL_NONE;

//--- M15 trend: EMA8 vs EMA50 + RSI in valid range
   bool m15_bullish = (emaFast_M15 > emaTrend_M15) && (rsi_M15 > 40 && rsi_M15 < 70);
   bool m15_bearish = (emaFast_M15 < emaTrend_M15) && (rsi_M15 > 30 && rsi_M15 < 60);

   if(!m15_bullish && !m15_bearish)
      return SIGNAL_NONE;

//--- ====== M5 ENTRY DATA (shift 1 = completed bar) ======
   double emaFast_M5 = GetIndicatorValue(h_emaFast_M5, 1);
   double emaSlow_M5 = GetIndicatorValue(h_emaSlow_M5, 1);
   double rsi_M5     = GetIndicatorValue(h_rsi_M5, 1);
   double atr_M5     = GetIndicatorValue(h_atr_M5, 1);

   if(emaFast_M5 == 0 || emaSlow_M5 == 0 || rsi_M5 == 0 || atr_M5 == 0)
      return SIGNAL_NONE;

//--- ====== CANDLESTICK STRUCTURE ======
   double o1, h1, l1, c1;
   double o2, h2, l2, c2;
   if(!GetCandle(1, o1, h1, l1, c1)) return SIGNAL_NONE;
   if(!GetCandle(2, o2, h2, l2, c2)) return SIGNAL_NONE;

   double bodySize1 = MathAbs(c1 - o1);
   double range1    = h1 - l1;
   double bodySize2 = MathAbs(c2 - o2);

   // Reject dojis and thin candles
   if(range1 == 0 || bodySize1 < range1 * 0.3)
      return SIGNAL_NONE;

//--- ====== BUY SIGNAL ======
   if(m15_bullish)
     {
      bool ema_cross_up    = (emaFast_M5 > emaSlow_M5);
      bool rsi_ok          = (rsi_M5 < InpRSI_BuyBelow);
      bool bullish_candle  = (c1 > o1) && (bodySize1 > bodySize2 * 0.5);
      bool close_above_ema = (c1 > emaFast_M5);

      int confirmations = 0;
      if(ema_cross_up)    confirmations++;
      if(rsi_ok)          confirmations++;
      if(bullish_candle)  confirmations++;
      if(close_above_ema) confirmations++;

      // Reduced session: all 4 must align. Normal: 3 of 4.
      int required = (g_sessionPower == SESSION_REDUCED) ? 4 : 3;
      if(confirmations >= required)
         return SIGNAL_BUY;
     }

//--- ====== SELL SIGNAL ======
   if(m15_bearish)
     {
      bool ema_cross_dn    = (emaFast_M5 < emaSlow_M5);
      bool rsi_ok          = (rsi_M5 > InpRSI_SellAbove);
      bool bearish_candle  = (c1 < o1) && (bodySize1 > bodySize2 * 0.5);
      bool close_below_ema = (c1 < emaFast_M5);

      int confirmations = 0;
      if(ema_cross_dn)     confirmations++;
      if(rsi_ok)           confirmations++;
      if(bearish_candle)   confirmations++;
      if(close_below_ema)  confirmations++;

      int required = (g_sessionPower == SESSION_REDUCED) ? 4 : 3;
      if(confirmations >= required)
         return SIGNAL_SELL;
     }

   return SIGNAL_NONE;
  }

//+------------------------------------------------------------------+
//| Get M5 candle OHLC at given shift                                |
//+------------------------------------------------------------------+
bool GetCandle(int shift, double &o, double &h, double &l, double &c)
  {
   double buf_o[], buf_h[], buf_l[], buf_c[];
   ArraySetAsSeries(buf_o, true);
   ArraySetAsSeries(buf_h, true);
   ArraySetAsSeries(buf_l, true);
   ArraySetAsSeries(buf_c, true);

   if(CopyOpen(g_symbol, PERIOD_M5, shift, 1, buf_o)  != 1) return false;
   if(CopyHigh(g_symbol, PERIOD_M5, shift, 1, buf_h)  != 1) return false;
   if(CopyLow(g_symbol, PERIOD_M5, shift, 1, buf_l)   != 1) return false;
   if(CopyClose(g_symbol, PERIOD_M5, shift, 1, buf_c) != 1) return false;

   o = buf_o[0]; h = buf_h[0]; l = buf_l[0]; c = buf_c[0];
   return true;
  }

//+------------------------------------------------------------------+
//| HUNT — Find signal, open 5 trades simultaneously                 |
//+------------------------------------------------------------------+
void HuntForSignal()
  {
//--- Spread filter
   int spread = (int)SymbolInfoInteger(g_symbol, SYMBOL_SPREAD);
   if(spread > InpMaxSpread)
      return;

//--- Margin level check (0 means no positions = ok)
   double marginLevel = AccountInfoDouble(ACCOUNT_MARGIN_LEVEL);
   if(marginLevel > 0 && marginLevel < InpMinMarginLevel)
      return;

//--- Get signal
   ENUM_SIGNAL sig = GetSignal();
   if(sig == SIGNAL_NONE)
      return;

//--- ATR for SL
   double atr = GetIndicatorValue(h_atr_M5, 1);
   if(atr == 0)
      return;
   double slDistance = atr * InpSL_ATR_Multi;

//--- Recalc lot
   RecalcLot();
   double lot = g_currentLot;

//--- Max risk cap: total risk across all trades in cycle <= InpMaxRiskPct% of balance
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double maxRiskMoney = balance * InpMaxRiskPct / 100.0;
   if(g_tickSize > 0 && g_tickValue > 0)
     {
      double slTicks = slDistance / g_tickSize;
      double riskPerLotPerTrade = slTicks * g_tickValue;
      if(riskPerLotPerTrade > 0)
        {
         double capLot = maxRiskMoney / (riskPerLotPerTrade * InpTradesPerCycle);
         capLot = NormalizeLot(capLot);
         if(capLot > 0 && lot > capLot)
            lot = capLot;
        }
     }
   if(lot < g_lotMin)
      lot = g_lotMin;

//--- Get prices
   double ask = SymbolInfoDouble(g_symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(g_symbol, SYMBOL_BID);
   if(ask == 0 || bid == 0)
      return;

//--- Snapshot equity before cycle opens
   g_cycleOpenEquity = AccountInfoDouble(ACCOUNT_EQUITY);

//--- Open all trades
   int opened = 0;
   for(int i = 0; i < InpTradesPerCycle; i++)
     {
      bool result = false;

      if(sig == SIGNAL_BUY)
        {
         double entryPrice = SymbolInfoDouble(g_symbol, SYMBOL_ASK);
         double sl = NormalizeDouble(entryPrice - slDistance, g_digits);
         result = trade.Buy(lot, g_symbol, entryPrice, sl, 0, "QSP_BUY");
        }
      else
        {
         double entryPrice = SymbolInfoDouble(g_symbol, SYMBOL_BID);
         double sl = NormalizeDouble(entryPrice + slDistance, g_digits);
         result = trade.Sell(lot, g_symbol, entryPrice, sl, 0, "QSP_SELL");
        }

      if(result)
        {
         opened++;
        }
      else
        {
         Print("ORDER FAILED [", i+1, "/", InpTradesPerCycle, "]: ",
               trade.ResultRetcode(), " - ", trade.ResultRetcodeDescription());
         if(i == 0) break;  // if first fails, stop
        }
     }

   if(opened > 0)
     {
      g_mode = MODE_TRADING;
      g_openTradeCount = CountPositions();
      g_cycleCount++;
      Print("CYCLE #", g_cycleCount, " OPENED: ", opened, " trades | Lot=",
            DoubleToString(lot, 2), " | ", (sig == SIGNAL_BUY ? "BUY" : "SELL"),
            " | Spread=", spread, " | Target=",
            DoubleToString(g_currentTargetPct, 2), "%");
     }
  }

//+------------------------------------------------------------------+
//| Monitor profit — close ALL when dynamic target reached           |
//+------------------------------------------------------------------+
void MonitorProfitAndClose()
  {
   if(g_openTradeCount == 0)
      return;  // SL closure handled in OnTick safety block

   double liveProfit = TotalProfit();

//--- Dynamic target in account currency
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double targetMoney = balance * g_currentTargetPct / 100.0;

//--- Target reached — CLOSE ALL
   if(liveProfit >= targetMoney)
     {
      double grabbed = liveProfit;
      Print("TARGET HIT: $", DoubleToString(grabbed, 2),
            " >= Target $", DoubleToString(targetMoney, 2),
            " (", DoubleToString(g_currentTargetPct, 2), "% of ",
            DoubleToString(balance, 2), ")");
      CloseAll("Target reached");
      g_openTradeCount = CountPositions();
      OnCycleClosed(grabbed);
     }
  }

//+------------------------------------------------------------------+
//| Called after cycle ends — update streak, target, lot              |
//+------------------------------------------------------------------+
void OnCycleClosed(double cyclePL)
  {
   if(cyclePL >= 0)
     {
      g_winStreak++;
      g_totalWins++;

      //--- Grow target after each win
      g_currentTargetPct = g_currentTargetPct * InpTargetGrowMulti;
      if(g_currentTargetPct > InpMaxTargetPct)
         g_currentTargetPct = InpMaxTargetPct;

      Print("CYCLE WIN #", g_totalWins, " | Streak:", g_winStreak,
            " | PL: $", DoubleToString(cyclePL, 2),
            " | NextTarget: ", DoubleToString(g_currentTargetPct, 2), "%");
     }
   else
     {
      g_winStreak = 0;
      g_currentTargetPct = InpBaseTargetPct;  // reset target on loss
      g_totalLosses++;
      Print("CYCLE LOSS #", g_totalLosses,
            " | PL: $", DoubleToString(cyclePL, 2),
            " | Target reset to ", DoubleToString(g_currentTargetPct, 2), "%");
     }

//--- Recalculate lot (compounding applied inside)
   RecalcLot();

//--- Instant restart
   g_mode = MODE_BOOKED;
  }

//+------------------------------------------------------------------+
//| Close ALL positions with our magic number                        |
//+------------------------------------------------------------------+
void CloseAll(string reason)
  {
   int closed = 0;
   int maxRetries = 10;

   for(int attempt = 0; attempt < maxRetries; attempt++)
     {
      bool anyLeft = false;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         if(!posInfo.SelectByIndex(i))         continue;
         if(posInfo.Magic() != InpMagicNumber) continue;
         if(posInfo.Symbol() != g_symbol)      continue;

         anyLeft = true;
         ulong ticket = posInfo.Ticket();
         if(trade.PositionClose(ticket, 30))
            closed++;
         else
            Print("CLOSE FAILED ticket=", ticket, ": ",
                  trade.ResultRetcode(), " - ", trade.ResultRetcodeDescription());
        }
      if(!anyLeft) break;
      if(attempt < maxRetries - 1) Sleep(50);
     }

   if(closed > 0)
      Print("CLOSED ", closed, " positions | Reason: ", reason);
  }

//+------------------------------------------------------------------+
//| Count our open positions                                         |
//+------------------------------------------------------------------+
int CountPositions()
  {
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(!posInfo.SelectByIndex(i))         continue;
      if(posInfo.Magic() != InpMagicNumber) continue;
      if(posInfo.Symbol() != g_symbol)      continue;
      count++;
     }
   return count;
  }

//+------------------------------------------------------------------+
//| Total unrealized P/L (profit + swap + commission)                |
//+------------------------------------------------------------------+
double TotalProfit()
  {
   double total = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(!posInfo.SelectByIndex(i))         continue;
      if(posInfo.Magic() != InpMagicNumber) continue;
      if(posInfo.Symbol() != g_symbol)      continue;
      total += posInfo.Profit() + posInfo.Swap() + posInfo.Commission();
     }
   return total;
  }

//+------------------------------------------------------------------+
//| Total lots across all our positions                              |
//+------------------------------------------------------------------+
double TotalLots()
  {
   double total = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(!posInfo.SelectByIndex(i))         continue;
      if(posInfo.Magic() != InpMagicNumber) continue;
      if(posInfo.Symbol() != g_symbol)      continue;
      total += posInfo.Volume();
     }
   return total;
  }

//+------------------------------------------------------------------+
//| Breakeven — move SL to entry when price moves +InpBreakevenPips  |
//| Applied to ALL positions EVERY tick, including restart survivors  |
//+------------------------------------------------------------------+
void ApplyBreakevenAll()
  {
//--- Gold: InpBreakevenPips in price units (e.g. 2.0 = $2 move)
//--- For 2-digit gold (XAUUSDc): point=0.01, so 2.0 pips = 200 points = 2.00 price
//--- For 3-digit: point=0.001, so 2.0 pips = 2000 points
//--- We interpret InpBreakevenPips as price movement (e.g. 2.0 = $2.00 move in gold price)
   double beDistance = InpBreakevenPips;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(!posInfo.SelectByIndex(i))         continue;
      if(posInfo.Magic() != InpMagicNumber) continue;
      if(posInfo.Symbol() != g_symbol)      continue;

      double openPrice = posInfo.PriceOpen();
      double currentSL = posInfo.StopLoss();
      ulong  ticket    = posInfo.Ticket();

      if(posInfo.PositionType() == POSITION_TYPE_BUY)
        {
         double bid = SymbolInfoDouble(g_symbol, SYMBOL_BID);
         if(bid >= openPrice + beDistance)
           {
            double newSL = NormalizeDouble(openPrice + g_point, g_digits);
            if(currentSL < openPrice)
               trade.PositionModify(ticket, newSL, posInfo.TakeProfit());
           }
        }
      else if(posInfo.PositionType() == POSITION_TYPE_SELL)
        {
         double ask = SymbolInfoDouble(g_symbol, SYMBOL_ASK);
         if(ask <= openPrice - beDistance)
           {
            double newSL = NormalizeDouble(openPrice - g_point, g_digits);
            if(currentSL > openPrice || currentSL == 0)
               trade.PositionModify(ticket, newSL, posInfo.TakeProfit());
           }
        }
     }
  }

//+------------------------------------------------------------------+
//| Lot Calculation with Compounding                                 |
//+------------------------------------------------------------------+
void RecalcLot()
  {
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double baseLot = balance / InpLotDivisor;

//--- Win streak boost: every InpWinStreakForBoost consecutive wins, multiply lot
   if(g_winStreak >= InpWinStreakForBoost)
     {
      int boosts = g_winStreak / InpWinStreakForBoost;
      for(int i = 0; i < boosts; i++)
         baseLot *= InpLotBoostMulti;
     }

//--- Normalize to broker lot step
   baseLot = NormalizeLot(baseLot);

//--- Enforce broker limits
   if(baseLot < g_lotMin) baseLot = g_lotMin;
   if(baseLot > g_lotMax) baseLot = g_lotMax;

   g_currentLot = baseLot;
  }

//+------------------------------------------------------------------+
//| Normalize lot to broker step size                                |
//+------------------------------------------------------------------+
double NormalizeLot(double lot)
  {
   if(g_lotStep <= 0) return lot;
   return MathFloor(lot / g_lotStep) * g_lotStep;
  }

//+------------------------------------------------------------------+
//| Read single indicator buffer value at shift                      |
//+------------------------------------------------------------------+
double GetIndicatorValue(int handle, int shift)
  {
   double buf[];
   ArraySetAsSeries(buf, true);
   if(CopyBuffer(handle, 0, shift, 1, buf) != 1)
      return 0;
   return buf[0];
  }

//+------------------------------------------------------------------+
//| Rebuild state from broker positions on EA restart                |
//+------------------------------------------------------------------+
void RebuildStateFromPositions()
  {
   int count = CountPositions();
   if(count > 0)
     {
      g_openTradeCount = count;
      g_mode = MODE_TRADING;
      g_liveProfit = TotalProfit();
      g_cycleOpenEquity = AccountInfoDouble(ACCOUNT_EQUITY) - g_liveProfit;
      Print("RESTART RECOVERY: Found ", count, " positions | LivePL=",
            DoubleToString(g_liveProfit, 2),
            " | Estimated CycleOpenEquity=",
            DoubleToString(g_cycleOpenEquity, 2));
     }
   else
     {
      g_mode = MODE_HUNTING;
     }
  }

//+------------------------------------------------------------------+
//| DASHBOARD — Top left corner, updates every tick                  |
//+------------------------------------------------------------------+
void UpdateDashboard()
  {
   int x = 10;
   int y = 25;
   int dy = 18;
   color cHeader = clrGold;
   color cText   = clrWhite;
   color cGreen  = clrLime;
   color cRed    = clrTomato;
   color cYellow = clrYellow;

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);
   double targetMoney = balance * g_currentTargetPct / 100.0;

//--- Header
   DashLabel("hdr", x, y, "=== QUICK SCALPER PRO ===", cHeader, 11);
   y += dy + 4;

//--- Balance / Equity
   DashLabel("bal", x, y,
      "Balance: " + DoubleToString(balance, 2) +
      "  |  Equity: " + DoubleToString(equity, 2), cText, 9);
   y += dy;

//--- Today P/L
   color plClr = (g_todayPL >= 0) ? cGreen : cRed;
   DashLabel("tpl", x, y,
      "Today P/L: " + DoubleToString(g_todayPL, 2), plClr, 9);
   y += dy;

//--- Cycle live profit
   color lpClr = (g_liveProfit >= 0) ? cGreen : cRed;
   DashLabel("clp", x, y,
      "Cycle Profit: " + DoubleToString(g_liveProfit, 2) +
      "  /  Target: " + DoubleToString(targetMoney, 2), lpClr, 10);
   y += dy;

//--- Open trades
   DashLabel("trd", x, y,
      "Open Trades: " + IntegerToString(g_openTradeCount) +
      "  |  Lots: " + DoubleToString(TotalLots(), 2), cText, 9);
   y += dy;

//--- Win streak + record
   DashLabel("stk", x, y,
      "Win Streak: " + IntegerToString(g_winStreak) +
      "  |  W:" + IntegerToString(g_totalWins) +
      "  L:" + IntegerToString(g_totalLosses), cText, 9);
   y += dy;

//--- Lot size
   DashLabel("lot", x, y,
      "Lot Size: " + DoubleToString(g_currentLot, 2), cText, 9);
   y += dy;

//--- Profit target
   DashLabel("tgt", x, y,
      "Profit Target: " + DoubleToString(g_currentTargetPct, 2) + "% ($" +
      DoubleToString(targetMoney, 2) + ")", cYellow, 9);
   y += dy;

//--- Session
   string sessStr = "";
   switch(g_sessionPower)
     {
      case SESSION_OFF:       sessStr = "DEAD ZONE";     break;
      case SESSION_REDUCED:   sessStr = "REDUCED";        break;
      case SESSION_FULL:      sessStr = "FULL POWER";     break;
      case SESSION_MAX_AGGRO: sessStr = "MAX AGGRESSION"; break;
     }
   color sessClr = (g_sessionPower >= SESSION_FULL) ? cGreen :
                    (g_sessionPower == SESSION_REDUCED) ? cYellow : clrGray;
   DashLabel("ses", x, y, "Session: " + sessStr, sessClr, 9);
   y += dy;

//--- EA Mode
   string modeStr = "";
   color  modeClr = cText;
   switch(g_mode)
     {
      case MODE_HUNTING:  modeStr = "HUNTING";  modeClr = cYellow; break;
      case MODE_TRADING:  modeStr = "TRADING";  modeClr = cGreen;  break;
      case MODE_BOOKED:   modeStr = "BOOKED";   modeClr = clrCyan; break;
      case MODE_SLEEPING: modeStr = "SLEEPING"; modeClr = clrGray; break;
     }
   DashLabel("mod", x, y, "Mode: " + modeStr, modeClr, 10);
   y += dy;

//--- Spread + news
   int spread = (int)SymbolInfoInteger(g_symbol, SYMBOL_SPREAD);
   color spClr = (spread <= InpMaxSpread) ? cText : cRed;
   string extra = "";
   if(g_newsPauseBarsLeft > 0)
      extra = "  | NEWS PAUSE: " + IntegerToString(g_newsPauseBarsLeft);
   DashLabel("spr", x, y,
      "Spread: " + IntegerToString(spread) + " pts" + extra, spClr, 9);
   y += dy;

//--- Cycles today
   DashLabel("cyc", x, y,
      "Cycles Today: " + IntegerToString(g_cycleCount), cText, 9);
  }

//+------------------------------------------------------------------+
//| Dashboard label helper                                           |
//+------------------------------------------------------------------+
void DashLabel(string id, int x, int y, string text, color clr, int fontSize)
  {
   string name = g_dashPrefix + id;

   if(ObjectFind(0, name) < 0)
     {
      ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0);
      ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
      ObjectSetInteger(0, name, OBJPROP_ANCHOR, ANCHOR_LEFT_UPPER);
      ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
      ObjectSetInteger(0, name, OBJPROP_BACK, false);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
     }

   ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
   ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
   ObjectSetString(0, name, OBJPROP_TEXT, text);
   ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
   ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fontSize);
  }

//+------------------------------------------------------------------+
//| Remove all dashboard objects                                     |
//+------------------------------------------------------------------+
void DashboardRemove()
  {
   ObjectsDeleteAll(0, g_dashPrefix);
  }
//+------------------------------------------------------------------+
