package cn.wxfc.manager;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.PowerManager;

/** 시스템 알람이 1분마다(절전 중에는 몇 분마다) 깨워서 새 알림을 확인하고, 다음 확인을 다시 예약합니다. */
public class TickReceiver extends BroadcastReceiver {
  @Override public void onReceive(Context c, Intent i) {
    final Context app = c.getApplicationContext();
    final PendingResult pr = goAsync();
    PowerManager pm = app.getSystemService(PowerManager.class);
    final PowerManager.WakeLock wl = pm == null ? null : pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "wxfc:poll");
    if (wl != null) wl.acquire(28_000L);   // 확인하는 동안만 잠깐 깨어 있음 (최대 28초)
    new Thread(() -> {
      try { PollService.pollOnce(app); } catch (Exception ignored) { /* 다음 주기에 다시 */ }
      finally {
        PollService.schedule(app);
        if (wl != null && wl.isHeld()) wl.release();
        pr.finish();
      }
    }, "wxfc-tick").start();
  }
}
