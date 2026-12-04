package com.aydworks.obdeep;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.RadialGradient;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.view.Choreographer;
import android.view.View;
import java.util.Locale;

final class Dial extends View implements Choreographer.FrameCallback {
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final boolean night;
    private final String title;
    private final String unit;
    private final int maximum;
    private final int redline;
    private final boolean animate;
    private Double sampled;
    private double needle;
    private long prior;
    private boolean scheduled;

    Dial(Context context, boolean night, String title, String unit, int maximum, int redline, boolean animate) {
        super(context);
        this.night = night;
        this.title = title;
        this.unit = unit;
        this.maximum = maximum;
        this.redline = redline;
        this.animate = animate;
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_YES);
        setContentDescription(title);
    }

    void value(Double value) {
        if (java.util.Objects.equals(sampled, value)) return;
        sampled = value;
        setContentDescription(title + ": " + (value == null ? "—" : Math.round(value) + " " + unit));
        if (value == null || !animate) {
            needle = value == null ? 0 : value;
            invalidate();
        } else if (!scheduled && isAttachedToWindow()) {
            scheduled = true;
            prior = 0;
            Choreographer.getInstance().postFrameCallback(this);
        }
    }

    @Override public void doFrame(long now) {
        if (sampled == null || !isAttachedToWindow()) { scheduled = false; return; }
        if (prior > 0) needle += (sampled - needle) * (1 - Math.exp(-(now - prior) / 90_000_000.0));
        prior = now;
        scheduled = Math.abs(sampled - needle) > .3;
        if (scheduled) Choreographer.getInstance().postFrameCallback(this);
        else needle = sampled;
        invalidate();
    }

    @Override protected void onDetachedFromWindow() {
        Choreographer.getInstance().removeFrameCallback(this);
        scheduled = false;
        super.onDetachedFromWindow();
    }

    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        float cx = getWidth() / 2f, cy = getHeight() / 2f;
        float radius = Math.min(cx, cy) * .91f;
        if (radius <= 0) return;
        int text = night ? 0xFFF8FAFC : 0xFF101827;
        int muted = night ? 0xFF94A3B8 : 0xFF64748B;
        paint.setShader(new LinearGradient(cx - radius, cy - radius, cx + radius, cy + radius,
            new int[]{0xFFCFD9E5, 0xFF394758, 0xFFB9C5D3}, null, Shader.TileMode.CLAMP));
        canvas.drawCircle(cx, cy, radius, paint);
        paint.setShader(new RadialGradient(cx, cy - radius * .35f, radius * 1.45f,
            night ? 0xFF202C3D : Color.WHITE, night ? 0xFF0B0F16 : 0xFFDDE5EF, Shader.TileMode.CLAMP));
        canvas.drawCircle(cx, cy, radius * .96f, paint);
        paint.setShader(null);
        paint.setTextAlign(Paint.Align.CENTER);
        paint.setTypeface(Typeface.create("monospace", Typeface.BOLD));
        for (int index = 0; index <= 40; index++) {
            double angle = Math.toRadians(135 + index * 270.0 / 40);
            float x = (float) Math.cos(angle), y = (float) Math.sin(angle);
            boolean major = index % 5 == 0;
            paint.setColor(redline > 0 && index * maximum / 40 >= redline ? 0xFFE54652 : major ? text : muted);
            paint.setStrokeWidth(radius * (major ? .019f : .008f));
            float inside = radius * (major ? .77f : .83f);
            canvas.drawLine(cx + x * inside, cy + y * inside, cx + x * radius * .89f, cy + y * radius * .89f, paint);
            if (major) {
                paint.setTextSize(radius * .13f);
                String mark = maximum >= 1000 ? String.format(Locale.ROOT, "%.1f", index * maximum / 40000.0)
                    : String.valueOf(index * maximum / 40);
                canvas.drawText(mark, cx + x * radius * .66f, cy + y * radius * .66f + radius * .04f, paint);
            }
        }
        paint.setColor(0xFFF24655);
        if (sampled != null) {
            double angle = Math.toRadians(135 + Math.min(1, Math.max(0, needle / maximum)) * 270);
            float x = (float) Math.cos(angle), y = (float) Math.sin(angle);
            paint.setStrokeWidth(radius * .038f);
            canvas.drawLine(cx - x * radius * .12f, cy - y * radius * .12f, cx + x * radius * .86f, cy + y * radius * .86f, paint);
        }
        paint.setColor(0xFF8797A8);
        canvas.drawCircle(cx, cy, radius * .087f, paint);
        paint.setColor(text);
        paint.setTextSize(radius * .23f);
        canvas.drawText(sampled == null ? "—" : String.valueOf(Math.round(sampled)), cx, cy + radius * .45f, paint);
        paint.setColor(muted);
        paint.setTextSize(radius * .108f);
        canvas.drawText(title + " · " + unit, cx, cy + radius * .64f, paint);
    }
}
