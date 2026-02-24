//+------------------------------------------------------------------+
//|                                              GoldScalperPro.mq5  |
//|                          Gold XAUUSDc Instant Profit Grab Scalper |
//|                              Exness Cents Account - M5 Chart      |
//+------------------------------------------------------------------+
#property copyright   "GoldScalperPro"
#property version     "1.00"
#property description "XAUUSDc Instant Profit Grab Scalper - Never Stops Printing"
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

input group "=== INSTANT PROFIT GRAB ==="
input double   InpSpreadCostMulti   = 1.5;        // Close when profit > spread cost x this
input int      InpMomentumPoints    = 50;          // Momentum close: single trade points

input group "=== COMPOUNDING ==="
input double   InpLotBoostMulti     = 1.3;         // Lot multiplier after 3 consecutive wins
input int      InpWinStreakForBoost  = 3;           // Wins needed for lot boost

input group "=== PROTECTION ==="
input double   InpDailyLossLimit    = 5.0;         // Daily loss limit %
input double   InpMinMarginLevel    = 400.0;       // Minimum margin level %
input int      InpMaxSpread         = 150;         // Max spread in points (gold is wider)
input double   InpBreakevenPips     = 2.0;         // Breakeven trigger pips (gold = 20 points)
input int      InpFridayCloseHour   = 18;          // Friday close hour GMT
input double   InpNewsATR_Multi     = 3.0;         // News pause: ATR spike multiplier
input int      InpNewsPauseBars     = 8;           // Bars to pause after news spike

//+------------------------------------------------------------------+
//| Global Variables                                                 |
//+------------------------------------------------------------------+
CTrade         trade;
CPositionInfo  posInfo;

//--- Symbol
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
bool           g_dailyLimitHit;
bool           g_fridayShutdown;
datetime       g_lastBarTime_M5;
int            g_newsPauseBarsLeft;
double         g_avgATR;
int            g_cycleCount;
datetime       g_lastTradeDay;
double         g_cycleOpenEquity;  // equity snapshot when cycle opened

//--- Dashboard
string         g_dashPrefix = "GSP_";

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
   g_point  = SymbolInfoDouble(g_symbol, SYMBOL_POINT);
   g_tickSize = SymbolInfoDouble(g_symbol, SYMBOL_TRADE_TICK_SIZE);
   g_digits = (int)SymbolInfoInteger(g_symbol, SYMBOL_DIGITS);
   g_lotStep = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_STEP);
   g_lotMin  = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MIN);
   g_lotMax  = SymbolInfoDouble(g_symbol, SYMBOL_VOLUME_MAX);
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

//--- Validate handles
   if(h_emaFast_M5 == INVALID_HANDLE || h_emaSlow_M5 == INVALID_HANDLE ||
      h_rsi_M5 == INVALID_HANDLE || h_atr_M5 == INVALID_HANDLE ||
      h_emaTrend_M15 == INVALID_HANDLE || h_emaFast_M15 == INVALID_HANDLE ||
      h_rsi_M15 == INVALID_HANDLE || h_atr_M15 == INVALID_HANDLE)
     {
      Print("ERROR: Failed to create indicator handles");
      return INIT_FAILED;
     }

//--- Trade setup
   trade.SetExpertMagicNumber(InpMagicNumber);
   trade.SetDeviationInPoints(30);
   trade.SetTypeFilling(DetectFillPolicy());

//--- Initialize state
   g_mode           = MODE_HUNTING;
   g_winStreak      = 0;
   g_totalWins      = 0;
   g_totalLosses    = 0;
   g_currentLot     = InpMinLot;
   g_dayOpenEquity  = AccountInfoDouble(ACCOUNT_EQUITY);
   g_todayPL        = 0;
   g_openTradeCount = 0;
   g_liveProfit     = 0;
   g_dailyLimitHit  = false;
   g_fridayShutdown = false;
   g_lastBarTime_M5 = 0;
   g_newsPauseBarsLeft = 0;
   g_avgATR         = 0;
   g_cycleCount     = 0;
   g_lastTradeDay   = 0;
   g_cycleOpenEquity = 0;

//--- Rebuild state from open positions (restart recovery)
   RebuildStateFromPositions();

//--- Calculate initial lot
   RecalcLot();

   Print("GoldScalperPro initialized on ", g_symbol);
   Print("Point=", g_point, " Digits=", g_digits, " LotStep=", g_lotStep);
   Print("Base lot=", g_currentLot, " Day equity=", g_dayOpenEquity);

   return INIT_SUCCEEDED;
  }

//+------------------------------------------------------------------+
//| Expert deinitialization                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
  {
//--- Release indicators
   if(h_emaFast_M5 != INVALID_HANDLE)   IndicatorRelease(h_emaFast_M5);
   if(h_emaSlow_M5 != INVALID_HANDLE)   IndicatorRelease(h_emaSlow_M5);
   if(h_rsi_M5 != INVALID_HANDLE)       IndicatorRelease(h_rsi_M5);
   if(h_atr_M5 != INVALID_HANDLE)       IndicatorRelease(h_atr_M5);
   if(h_emaTrend_M15 != INVALID_HANDLE) IndicatorRelease(h_emaTrend_M15);
   if(h_emaFast_M15 != INVALID_HANDLE)  IndicatorRelease(h_emaFast_M15);
   if(h_rsi_M15 != INVALID_HANDLE)      IndicatorRelease(h_rsi_M15);
   if(h_atr_M15 != INVALID_HANDLE)      IndicatorRelease(h_atr_M15);

//--- Remove dashboard
   DashboardRemove();

   Print("GoldScalperPro deinitialized. Reason: ", reason);
  }

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
  {
//--- Update symbol info
   g_tickValue = SymbolInfoDouble(g_symbol, SYMBOL_TRADE_TICK_VALUE);

//--- Daily reset check
   CheckDailyReset();

//--- Count open positions and calculate live profit
   g_openTradeCount = CountPositions();
   g_liveProfit     = TotalProfit();

//--- Apply breakeven to ALL positions every tick (including restart survivors)
   ApplyBreakevenAll();

//--- Check daily loss limit
   g_todayPL = AccountInfoDouble(ACCOUNT_EQUITY) - g_dayOpenEquity;
   if(!g_dailyLimitHit && g_dayOpenEquity > 0)
     {
      double lossLimit = g_dayOpenEquity * InpDailyLossLimit / 100.0;
      if(g_todayPL <= -lossLimit)
        {
         Print("DAILY LOSS LIMIT HIT: ", g_todayPL, " / -", lossLimit);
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

//--- Friday shutdown check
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
   if(dt.day_of_week != 5)
      g_fridayShutdown = false;

//--- Session filter
   g_sessionPower = GetSessionPower(dt);
   if(g_sessionPower == SESSION_OFF)
     {
      g_mode = (g_openTradeCount > 0) ? MODE_TRADING : MODE_SLEEPING;
      if(g_openTradeCount > 0)
        {
         MonitorProfitAndClose();
         CheckMomentumClose();
        }
      UpdateDashboard();
      return;
     }

//--- News spike detection (ATR based)
   CheckNewsPause();
   if(g_newsPauseBarsLeft > 0)
     {
      if(g_openTradeCount > 0)
        {
         MonitorProfitAndClose();
         CheckMomentumClose();
        }
      UpdateDashboard();
      return;
     }

//--- Main state machine
   switch(g_mode)
     {
      case MODE_HUNTING:
         HuntForSignal();
         break;

      case MODE_TRADING:
         MonitorProfitAndClose();
         CheckMomentumClose();
         break;

      case MODE_BOOKED:
         //--- Instant restart: go right back to hunting same tick
         g_mode = MODE_HUNTING;
         HuntForSignal();
         break;

      case MODE_SLEEPING:
         if(g_sessionPower != SESSION_OFF && !g_dailyLimitHit && !g_fridayShutdown)
            g_mode = MODE_HUNTING;
         break;
     }

//--- Refresh count after state machine (closes may have happened)
   g_openTradeCount = CountPositions();

//--- Safety: if open trades exist, must be TRADING
   if(g_openTradeCount > 0 && g_mode != MODE_TRADING)
      g_mode = MODE_TRADING;

//--- Detect SL closure: mode is TRADING but no trades left
   if(g_openTradeCount == 0 && g_mode == MODE_TRADING)
     {
      double cyclePL = AccountInfoDouble(ACCOUNT_EQUITY) - g_cycleOpenEquity;
      OnCycleClosed(cyclePL);
     }

//--- Update dashboard every tick
   UpdateDashboard();
  }

//+------------------------------------------------------------------+
//| Daily Reset                                                      |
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
      g_lastTradeDay   = today;
      g_dayOpenEquity  = AccountInfoDouble(ACCOUNT_EQUITY);
      g_todayPL        = 0;
      g_dailyLimitHit  = false;
      g_winStreak      = 0;
      g_cycleCount     = 0;
      RecalcLot();
      Print("NEW DAY RESET: Equity=", g_dayOpenEquity, " Lot=", g_currentLot);
     }
  }

//+------------------------------------------------------------------+
//| Session Power                                                    |
//+------------------------------------------------------------------+
ENUM_SESSION_POWER GetSessionPower(MqlDateTime &dt)
  {
   int hour = dt.hour;

   //--- Dead zone 21:00-01:00 GMT
   if(hour >= 21 || hour < 1)
      return SESSION_OFF;

   //--- Asian reduced 02:00-07:00 GMT
   if(hour >= 2 && hour < 7)
      return SESSION_REDUCED;

   //--- London open max aggression 08:00-09:00 GMT
   if(hour == 8)
      return SESSION_MAX_AGGRO;

   //--- London session 09:00-12:00 GMT
   if(hour >= 9 && hour < 12)
      return SESSION_FULL;

   //--- London-NY overlap max aggression 12:00-15:00 GMT
   if(hour >= 12 && hour < 15)
      return SESSION_MAX_AGGRO;

   //--- NY session 15:00-17:00 GMT
   if(hour >= 15 && hour < 17)
      return SESSION_FULL;

   //--- Transition hours 01, 07, 17-20
   if(hour == 1 || hour == 7)
      return SESSION_REDUCED;

   if(hour >= 17 && hour < 21)
      return SESSION_REDUCED;

   return SESSION_OFF;
  }

//+------------------------------------------------------------------+
//| News Spike Detection                                             |
//+------------------------------------------------------------------+
void CheckNewsPause()
  {
//--- Decrement pause on new M5 bar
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
               Print("NEWS PAUSE ended, resuming");
           }
        }
     }

//--- Check ATR spike
   if(g_newsPauseBarsLeft == 0)
     {
      double atrCurrent = GetIndicatorValue(h_atr_M5, 1);
      double atrAvg     = GetATRAverage(h_atr_M5, 20, 2);

      if(atrAvg > 0 && atrCurrent > atrAvg * InpNewsATR_Multi)
        {
         g_newsPauseBarsLeft = InpNewsPauseBars;
         Print("NEWS SPIKE DETECTED: ATR=", atrCurrent, " Avg=", atrAvg,
               " Pausing ", InpNewsPauseBars, " bars");
        }

      g_avgATR = atrAvg;
     }
  }

//+------------------------------------------------------------------+
//| Get ATR average over N bars starting from shift                  |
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
//| Signal Engine - Multi Timeframe Confirmation                     |
//+------------------------------------------------------------------+
ENUM_SIGNAL GetSignal()
  {
//--- Get M15 trend data (shift 1 = completed bar, no repainting)
   double emaTrend_M15 = GetIndicatorValue(h_emaTrend_M15, 1);
   double emaFast_M15  = GetIndicatorValue(h_emaFast_M15, 1);
   double rsi_M15      = GetIndicatorValue(h_rsi_M15, 1);

   if(emaTrend_M15 == 0 || emaFast_M15 == 0 || rsi_M15 == 0)
      return SIGNAL_NONE;

//--- M15 trend direction
   bool m15_bullish = (emaFast_M15 > emaTrend_M15) && (rsi_M15 > 40 && rsi_M15 < 70);
   bool m15_bearish = (emaFast_M15 < emaTrend_M15) && (rsi_M15 > 30 && rsi_M15 < 60);

   if(!m15_bullish && !m15_bearish)
      return SIGNAL_NONE;

//--- Get M5 entry data (shift 1 = completed bar)
   double emaFast_M5 = GetIndicatorValue(h_emaFast_M5, 1);
   double emaSlow_M5 = GetIndicatorValue(h_emaSlow_M5, 1);
   double rsi_M5     = GetIndicatorValue(h_rsi_M5, 1);
   double atr_M5     = GetIndicatorValue(h_atr_M5, 1);

   if(emaFast_M5 == 0 || emaSlow_M5 == 0 || rsi_M5 == 0 || atr_M5 == 0)
      return SIGNAL_NONE;

//--- Get M5 candle data for candlestick structure
   double open1, high1, low1, close1;
   double open2, high2, low2, close2;
   if(!GetCandle(1, open1, high1, low1, close1))
      return SIGNAL_NONE;
   if(!GetCandle(2, open2, high2, low2, close2))
      return SIGNAL_NONE;

   double bodySize1 = MathAbs(close1 - open1);
   double range1    = high1 - low1;
   double bodySize2 = MathAbs(close2 - open2);

//--- Minimum candle quality: body must be meaningful relative to range
   if(range1 == 0 || bodySize1 < range1 * 0.3)
      return SIGNAL_NONE;

//--- BUY SIGNAL
   if(m15_bullish)
     {
      bool ema_cross_up  = (emaFast_M5 > emaSlow_M5);
      bool rsi_ok        = (rsi_M5 < InpRSI_BuyBelow);
      bool bullish_candle = (close1 > open1) && (bodySize1 > bodySize2 * 0.5);
      bool close_above_ema = (close1 > emaFast_M5);

      //--- For reduced sessions require all 4, otherwise 3 of 4
      int confirmations = 0;
      if(ema_cross_up)    confirmations++;
      if(rsi_ok)          confirmations++;
      if(bullish_candle)  confirmations++;
      if(close_above_ema) confirmations++;

      int required = (g_sessionPower == SESSION_REDUCED) ? 4 : 3;
      if(confirmations >= required)
         return SIGNAL_BUY;
     }

//--- SELL SIGNAL
   if(m15_bearish)
     {
      bool ema_cross_dn   = (emaFast_M5 < emaSlow_M5);
      bool rsi_ok         = (rsi_M5 > InpRSI_SellAbove);
      bool bearish_candle = (close1 < open1) && (bodySize1 > bodySize2 * 0.5);
      bool close_below_ema = (close1 < emaFast_M5);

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
//| Get completed candle data (shift from current)                   |
//+------------------------------------------------------------------+
bool GetCandle(int shift, double &o, double &h, double &l, double &c)
  {
   double buf_o[], buf_h[], buf_l[], buf_c[];
   ArraySetAsSeries(buf_o, true);
   ArraySetAsSeries(buf_h, true);
   ArraySetAsSeries(buf_l, true);
   ArraySetAsSeries(buf_c, true);

   if(CopyOpen(g_symbol, PERIOD_M5, shift, 1, buf_o) != 1) return false;
   if(CopyHigh(g_symbol, PERIOD_M5, shift, 1, buf_h) != 1) return false;
   if(CopyLow(g_symbol, PERIOD_M5, shift, 1, buf_l) != 1)  return false;
   if(CopyClose(g_symbol, PERIOD_M5, shift, 1, buf_c) != 1) return false;

   o = buf_o[0]; h = buf_h[0]; l = buf_l[0]; c = buf_c[0];
   return true;
  }

//+------------------------------------------------------------------+
//| Hunt for signal and execute cycle                                |
//+------------------------------------------------------------------+
void HuntForSignal()
  {
//--- Spread filter
   int spread = (int)SymbolInfoInteger(g_symbol, SYMBOL_SPREAD);
   if(spread > InpMaxSpread)
      return;

//--- Margin level check
   double marginLevel = AccountInfoDouble(ACCOUNT_MARGIN_LEVEL);
   if(marginLevel > 0 && marginLevel < InpMinMarginLevel)
      return;

//--- Get signal
   ENUM_SIGNAL sig = GetSignal();
   if(sig == SIGNAL_NONE)
      return;

//--- Calculate SL distance
   double atr = GetIndicatorValue(h_atr_M5, 1);
   if(atr == 0)
      return;

   double slDistance = atr * InpSL_ATR_Multi;

//--- Recalc lot before opening
   RecalcLot();
   double lot = g_currentLot;

//--- Max risk cap
   double maxRiskMoney = (AccountInfoDouble(ACCOUNT_BALANCE) * InpMaxRiskPct / 100.0);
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

//--- Snapshot equity before cycle
   g_cycleOpenEquity = AccountInfoDouble(ACCOUNT_EQUITY);

//--- Open trades
   int opened = 0;
   for(int i = 0; i < InpTradesPerCycle; i++)
     {
      bool result = false;
      if(sig == SIGNAL_BUY)
        {
         double sl = NormalizeDouble(ask - slDistance, g_digits);
         result = trade.Buy(lot, g_symbol, ask, sl, 0, "GSP_BUY");
        }
      else if(sig == SIGNAL_SELL)
        {
         double sl = NormalizeDouble(bid + slDistance, g_digits);
         result = trade.Sell(lot, g_symbol, bid, sl, 0, "GSP_SELL");
        }

      if(result)
        {
         opened++;
        }
      else
        {
         Print("ORDER FAILED [", i+1, "]: ", trade.ResultRetcode(),
               " - ", trade.ResultRetcodeDescription());
         //--- If first order fails, don't keep trying
         if(i == 0)
            break;
        }
     }

   if(opened > 0)
     {
      g_mode = MODE_TRADING;
      g_openTradeCount = CountPositions();
      g_cycleCount++;
      Print("CYCLE #", g_cycleCount, " OPENED: ", opened, " trades | Lot=",
            DoubleToString(lot, 2), " | ", (sig == SIGNAL_BUY ? "BUY" : "SELL"),
            " | Spread=", spread);
     }
  }

//+------------------------------------------------------------------+
//| Monitor profit and close all when profit > spread cost           |
//+------------------------------------------------------------------+
void MonitorProfitAndClose()
  {
   if(g_openTradeCount == 0)
      return;  // SL closure handled in OnTick safety block

   double liveProfit = TotalProfit();
   double totalLots  = TotalLots();

   //--- Spread cost calculation
   int spreadPoints = (int)SymbolInfoInteger(g_symbol, SYMBOL_SPREAD);
   double spreadCost = spreadPoints * g_point * totalLots;
   //--- For accurate cost, use tick value
   if(g_tickSize > 0 && g_tickValue > 0)
      spreadCost = spreadPoints * g_point * totalLots * (g_tickValue / g_tickSize);

   //--- Instant profit grab: close when profit exceeds spread cost x multiplier
   if(liveProfit > spreadCost * InpSpreadCostMulti)
     {
      double grabbed = liveProfit;
      CloseAll("Profit grabbed");
      g_openTradeCount = CountPositions();
      Print("PROFIT GRABBED: $", DoubleToString(grabbed, 2),
            " SpreadCost: $", DoubleToString(spreadCost, 2));
      OnCycleClosed(grabbed);
      return;
     }
  }

//+------------------------------------------------------------------+
//| Momentum close - single trade hits spike target                  |
//+------------------------------------------------------------------+
void CheckMomentumClose()
  {
   if(g_openTradeCount == 0)
      return;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(!posInfo.SelectByIndex(i))
         continue;
      if(posInfo.Magic() != InpMagicNumber)
         continue;
      if(posInfo.Symbol() != g_symbol)
         continue;

      double profitPoints = 0;
      if(posInfo.PositionType() == POSITION_TYPE_BUY)
        {
         double bid = SymbolInfoDouble(g_symbol, SYMBOL_BID);
         profitPoints = (bid - posInfo.PriceOpen()) / g_point;
        }
      else if(posInfo.PositionType() == POSITION_TYPE_SELL)
        {
         double ask = SymbolInfoDouble(g_symbol, SYMBOL_ASK);
         profitPoints = (posInfo.PriceOpen() - ask) / g_point;
        }

      if(profitPoints >= InpMomentumPoints)
        {
         double grabbed = TotalProfit();
         Print("MOMENTUM SPIKE: Trade ", posInfo.Ticket(),
               " hit ", DoubleToString(profitPoints, 1), " points! Closing ALL.");
         CloseAll("Momentum spike");
         g_openTradeCount = CountPositions();
         OnCycleClosed(grabbed);
         return;
        }
     }
  }

//+------------------------------------------------------------------+
//| Called after a cycle closes                                       |
//+------------------------------------------------------------------+
void OnCycleClosed(double cyclePL)
  {
   if(cyclePL >= 0)
     {
      g_winStreak++;
      g_totalWins++;
      Print("CYCLE WIN #", g_totalWins, " Streak:", g_winStreak,
            " PL: $", DoubleToString(cyclePL, 2));
     }
   else
     {
      g_winStreak = 0;
      g_totalLosses++;
      Print("CYCLE LOSS #", g_totalLosses,
            " PL: $", DoubleToString(cyclePL, 2));
     }

//--- Recalculate lot with compounding
   RecalcLot();

//--- Instant restart: set to BOOKED, OnTick will immediately switch to HUNTING
   g_mode = MODE_BOOKED;
  }

//+------------------------------------------------------------------+
//| Close all positions with magic number                            |
//+------------------------------------------------------------------+
void CloseAll(string reason)
  {
   int closed = 0;
   int attempts = 0;
   int maxAttempts = 10;

   while(attempts < maxAttempts)
     {
      bool anyLeft = false;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         if(!posInfo.SelectByIndex(i))
            continue;
         if(posInfo.Magic() != InpMagicNumber)
            continue;
         if(posInfo.Symbol() != g_symbol)
            continue;

         anyLeft = true;
         ulong ticket = posInfo.Ticket();
         if(trade.PositionClose(ticket, 30))
           {
            closed++;
           }
         else
           {
            Print("CLOSE FAILED ticket ", ticket, ": ",
                  trade.ResultRetcode(), " - ", trade.ResultRetcodeDescription());
           }
        }

      if(!anyLeft)
         break;
      attempts++;
      if(attempts < maxAttempts)
         Sleep(50);
     }

   if(closed > 0)
      Print("CLOSED ", closed, " positions. Reason: ", reason);
  }

//+------------------------------------------------------------------+
//| Count our positions                                              |
//+------------------------------------------------------------------+
int CountPositions()
  {
   int count = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(!posInfo.SelectByIndex(i))
         continue;
      if(posInfo.Magic() != InpMagicNumber)
         continue;
      if(posInfo.Symbol() != g_symbol)
         continue;
      count++;
     }
   return count;
  }

//+------------------------------------------------------------------+
//| Total unrealized profit of our positions                         |
//+------------------------------------------------------------------+
double TotalProfit()
  {
   double total = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(!posInfo.SelectByIndex(i))
         continue;
      if(posInfo.Magic() != InpMagicNumber)
         continue;
      if(posInfo.Symbol() != g_symbol)
         continue;
      total += posInfo.Profit() + posInfo.Swap() + posInfo.Commission();
     }
   return total;
  }

//+------------------------------------------------------------------+
//| Total lots of all our open positions                             |
//+------------------------------------------------------------------+
double TotalLots()
  {
   double total = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(!posInfo.SelectByIndex(i))
         continue;
      if(posInfo.Magic() != InpMagicNumber)
         continue;
      if(posInfo.Symbol() != g_symbol)
         continue;
      total += posInfo.Volume();
     }
   return total;
  }

//+------------------------------------------------------------------+
//| Breakeven management for ALL positions every tick                |
//+------------------------------------------------------------------+
void ApplyBreakevenAll()
  {
//--- InpBreakevenPips interpreted as price movement (e.g. 2.0 = $2.00 move in gold)
   double beDistance = InpBreakevenPips;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      if(!posInfo.SelectByIndex(i))
         continue;
      if(posInfo.Magic() != InpMagicNumber)
         continue;
      if(posInfo.Symbol() != g_symbol)
         continue;

      double openPrice = posInfo.PriceOpen();
      double currentSL = posInfo.StopLoss();
      ulong  ticket    = posInfo.Ticket();

      if(posInfo.PositionType() == POSITION_TYPE_BUY)
        {
         double bid = SymbolInfoDouble(g_symbol, SYMBOL_BID);
         //--- Price moved up enough for breakeven
         if(bid >= openPrice + beDistance)
           {
            //--- SL not yet at or above entry
            double newSL = NormalizeDouble(openPrice + g_point, g_digits);
            if(currentSL < openPrice)
              {
               trade.PositionModify(ticket, newSL, posInfo.TakeProfit());
              }
           }
        }
      else if(posInfo.PositionType() == POSITION_TYPE_SELL)
        {
         double ask = SymbolInfoDouble(g_symbol, SYMBOL_ASK);
         //--- Price moved down enough for breakeven
         if(ask <= openPrice - beDistance)
           {
            double newSL = NormalizeDouble(openPrice - g_point, g_digits);
            if(currentSL > openPrice || currentSL == 0)
              {
               trade.PositionModify(ticket, newSL, posInfo.TakeProfit());
              }
           }
        }
     }
  }

//+------------------------------------------------------------------+
//| Lot calculation with compounding                                 |
//+------------------------------------------------------------------+
void RecalcLot()
  {
   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double baseLot = balance / InpLotDivisor;

//--- Win streak boost
   if(g_winStreak >= InpWinStreakForBoost)
     {
      int boosts = g_winStreak / InpWinStreakForBoost;
      for(int i = 0; i < boosts; i++)
         baseLot *= InpLotBoostMulti;
     }

//--- Normalize
   baseLot = NormalizeLot(baseLot);

//--- Enforce min/max
   if(baseLot < g_lotMin)
      baseLot = g_lotMin;
   if(baseLot > g_lotMax)
      baseLot = g_lotMax;

   g_currentLot = baseLot;
  }

//+------------------------------------------------------------------+
//| Normalize lot to broker step                                     |
//+------------------------------------------------------------------+
double NormalizeLot(double lot)
  {
   if(g_lotStep == 0)
      return lot;
   return MathFloor(lot / g_lotStep) * g_lotStep;
  }

//+------------------------------------------------------------------+
//| Get single indicator value                                       |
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
//| Rebuild state from existing positions on restart                 |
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
            " | EstCycleEquity=", DoubleToString(g_cycleOpenEquity, 2));
     }
   else
     {
      g_mode = MODE_HUNTING;
     }
  }

//+------------------------------------------------------------------+
//| Dashboard - Create/Update                                        |
//+------------------------------------------------------------------+
void UpdateDashboard()
  {
   int x = 10;
   int y = 25;
   int lineHeight = 18;
   color headerClr = clrGold;
   color textClr   = clrWhite;
   color greenClr  = clrLime;
   color redClr    = clrTomato;

   double balance = AccountInfoDouble(ACCOUNT_BALANCE);
   double equity  = AccountInfoDouble(ACCOUNT_EQUITY);

//--- Header
   DashLabel("header", x, y, "=== GOLD SCALPER PRO ===", headerClr, 11);
   y += lineHeight + 4;

//--- Balance / Equity
   DashLabel("balance", x, y,
             "Balance: " + DoubleToString(balance, 2) +
             "  |  Equity: " + DoubleToString(equity, 2), textClr, 9);
   y += lineHeight;

//--- Today PL
   color plClr = (g_todayPL >= 0) ? greenClr : redClr;
   DashLabel("todaypl", x, y,
             "Today P/L: " + DoubleToString(g_todayPL, 2), plClr, 9);
   y += lineHeight;

//--- Live profit (updates every tick)
   color lpClr = (g_liveProfit >= 0) ? greenClr : redClr;
   DashLabel("liveprofit", x, y,
             "Live Profit: " + DoubleToString(g_liveProfit, 2), lpClr, 10);
   y += lineHeight;

//--- Open trades
   DashLabel("trades", x, y,
             "Open Trades: " + IntegerToString(g_openTradeCount) +
             "  |  Lots: " + DoubleToString(TotalLots(), 2), textClr, 9);
   y += lineHeight;

//--- Win streak
   DashLabel("streak", x, y,
             "Win Streak: " + IntegerToString(g_winStreak) +
             "  |  W:" + IntegerToString(g_totalWins) +
             " L:" + IntegerToString(g_totalLosses), textClr, 9);
   y += lineHeight;

//--- Lot size
   DashLabel("lot", x, y,
             "Lot Size: " + DoubleToString(g_currentLot, 2), textClr, 9);
   y += lineHeight;

//--- Session
   string sessionStr = "";
   switch(g_sessionPower)
     {
      case SESSION_OFF:       sessionStr = "DEAD ZONE";      break;
      case SESSION_REDUCED:   sessionStr = "REDUCED";         break;
      case SESSION_FULL:      sessionStr = "FULL POWER";      break;
      case SESSION_MAX_AGGRO: sessionStr = "MAX AGGRESSION";  break;
     }
   color sessClr = (g_sessionPower >= SESSION_FULL) ? greenClr :
                    (g_sessionPower == SESSION_REDUCED) ? clrYellow : clrGray;
   DashLabel("session", x, y,
             "Session: " + sessionStr, sessClr, 9);
   y += lineHeight;

//--- Mode
   string modeStr = "";
   color  modeClr = textClr;
   switch(g_mode)
     {
      case MODE_HUNTING:  modeStr = "HUNTING";   modeClr = clrYellow;  break;
      case MODE_TRADING:  modeStr = "TRADING";   modeClr = greenClr;   break;
      case MODE_BOOKED:   modeStr = "BOOKED";    modeClr = clrCyan;    break;
      case MODE_SLEEPING: modeStr = "SLEEPING";  modeClr = clrGray;    break;
     }
   DashLabel("mode", x, y,
             "Mode: " + modeStr, modeClr, 10);
   y += lineHeight;

//--- Spread
   int spread = (int)SymbolInfoInteger(g_symbol, SYMBOL_SPREAD);
   color spClr = (spread <= InpMaxSpread) ? textClr : redClr;
   DashLabel("spread", x, y,
             "Spread: " + IntegerToString(spread) + " pts" +
             (g_newsPauseBarsLeft > 0 ? ("  | NEWS PAUSE: " + IntegerToString(g_newsPauseBarsLeft) + " bars") : ""),
             spClr, 9);
   y += lineHeight;

//--- Cycles today
   DashLabel("cycles", x, y,
             "Cycles Today: " + IntegerToString(g_cycleCount), textClr, 9);
  }

//+------------------------------------------------------------------+
//| Dashboard helper - create or update label                        |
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
//| Dashboard - Remove all objects                                   |
//+------------------------------------------------------------------+
void DashboardRemove()
  {
   ObjectsDeleteAll(0, g_dashPrefix);
  }
//+------------------------------------------------------------------+
