// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 Rafał Stańczuk and the Lanstoke contributors
package org.example.lskref;

import android.app.Activity;
import android.os.Bundle;
import android.os.SystemClock;
import android.widget.TextView;

/**
 * Debug builds only: a screen whose main thread stops answering for a while (the extra block_s, default 120 seconds,
 * from one second after it shows), so that a key sent to it raises the system's "isn't responding" dialog. Only the
 * local stack's real check starts it, to test device dismiss-dialogs (stop-app ends the block); the reference
 * suite's tests never do.
 */
public class BlockActivity extends Activity {
    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        TextView text = new TextView(this);
        text.setText("This screen stops answering for a while (a test of dismiss-dialogs).");
        setContentView(text);
    }

    @Override
    protected void onResume() {
        super.onResume();
        final long ms = getIntent().getIntExtra("block_s", 120) * 1000L;
        getWindow().getDecorView().postDelayed(() -> SystemClock.sleep(ms), 1000);
    }
}
