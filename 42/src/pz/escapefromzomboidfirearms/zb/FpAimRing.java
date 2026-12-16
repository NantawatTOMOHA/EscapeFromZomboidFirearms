package pz.escapefromzomboidfirearms.zb;

import java.lang.reflect.Field;
import java.lang.reflect.Member;

import me.zed_0xff.zombie_buddy.Patch;
import zombie.characters.IsoPlayer;
import zombie.inventory.types.HandWeapon;
import zombie.iso.sprite.IsoReticle;

/**
 * Viewpoint's aim ring while the first-person pose aims down sights. The four white arcs are the vanilla firearm reticle
 * (IsoReticle: its arms' offset is the hit chance), which Viewpoint reuses as its ring round the screen's
 * middle (its option gunplay.ring: the crosshair wanders inside it) and gates at CombatHooks.skipIsoReticle,
 * the entry of IsoReticle.render. hide (FpViewLatch.crosshair) clears only Viewpoint's crosshair dot,
 * which the ring never reads. At the exit of that gate the vanilla draw is skipped while the pose aims down
 * the sights of our weapon (FpAdsCamera.aiming: the AdsHideCrosshair option, our weapon in the layer, ADS
 * held or still visible), and at the hip while our live shot owner fires it; Viewpoint's own exit
 * (isoReticleDone) still runs and restores what it changed. Both only while the next shot is really ours
 * (hides: ShotOwner.nextShotOwned, the admission of that shot, not the owner's global readiness) - a shot the owner
 * would give to Viewpoint keeps Viewpoint's ring and dot, since its spread decides that shot.
 * Its own member table: a changed gate turns only this hide off (one log line).
 */
public final class FpAimRing {
    static final String[][] MEMBERS = {
        {"viewpoint.CombatHooks", "skipIsoReticle", "(Lzombie/iso/sprite/IsoReticle;)Z", "static"},
    };

    private static boolean checked, isoFieldsChecked;
    private static volatile boolean ready;
    private static Field fCurrentOffset, fTargetOffset, fMaxOffset, fAimPenalty;
    private static Field fAimingPositions, fMouseX, fMouseY;
    private static boolean isoShifted;
    private static int savedMouseX, savedMouseY, appliedMouseX, appliedMouseY;
    private static float savedAimX, savedAimY, appliedAimX, appliedAimY;
    public static volatile float lastIsoShiftPx;
    public static volatile long gates, hidden, actionHidden, offsetClamps, errors;
    public static volatile String status = "unchecked";

    private FpAimRing() { }

    static synchronized boolean detect() {
        if (checked) {
            return ready && ViewpointBridge.ready();
        }
        if (!ViewpointBridge.ready() && !ViewpointBridge.detect()) {
            return false;
        }
        checked = true;
        try {
            Member gate = ViewpointBridge.resolve(MEMBERS[0], FpAimRing.class.getClassLoader());
            if (gate == null) {
                status = "member " + MEMBERS[0][0] + "." + MEMBERS[0][1] + " " + MEMBERS[0][2] + " missing or changed";
                System.out.println("[TWZB] Viewpoint aim ring: " + status + ", hide off (bridge stays on)");
                return false;
            }
            ready = true;
            status = "on";
        } catch (Throwable t) {
            status = "lookup failed: " + t;
            System.out.println("[TWZB] Viewpoint aim ring: " + status + ", hide off (bridge stays on)");
        }
        return ready;
    }

    private static synchronized void detectIsoFields() {
        if (isoFieldsChecked) {
            return;
        }
        isoFieldsChecked = true;
        try {
            Field cur = IsoReticle.class.getDeclaredField("currentCrosshairOffset");
            Field tgt = IsoReticle.class.getDeclaredField("targetCrosshairOffset");
            Field max = IsoReticle.class.getDeclaredField("crosshairMaxOffset");
            Field pen = IsoReticle.class.getDeclaredField("targetAimPenalty");
            cur.setAccessible(true);
            tgt.setAccessible(true);
            max.setAccessible(true);
            pen.setAccessible(true);
            fCurrentOffset = cur;
            fTargetOffset = tgt;
            fMaxOffset = max;
            fAimPenalty = pen;
        } catch (Throwable ignored) {
        }
        try {
            Field ap = zombie.input.AimingReticle.class.getDeclaredField("aimingPositions");
            ap.setAccessible(true);
            fAimingPositions = ap;
        } catch (Throwable ignored) {
        }
        try {
            Class<?> mouseCls = Class.forName("zombie.input.Mouse", false, FpAimRing.class.getClassLoader());
            Field mx = mouseCls.getDeclaredField("x");
            Field my = mouseCls.getDeclaredField("y");
            mx.setAccessible(true);
            my.setAccessible(true);
            fMouseX = mx;
            fMouseY = my;
        } catch (Throwable ignored) {
        }
    }

    /** Restore any temporary panic-sway screen offset applied during IsoReticle.render without clobbering real cursor motion. */
    public static void restoreIsoReticle() {
        if (!isoShifted) {
            return;
        }
        isoShifted = false;
        try {
            if (fMouseX != null && fMouseY != null) {
                if (fMouseX.getInt(null) == appliedMouseX) {
                    fMouseX.setInt(null, savedMouseX);
                }
                if (fMouseY.getInt(null) == appliedMouseY) {
                    fMouseY.setInt(null, savedMouseY);
                }
            }
        } catch (Throwable ignored) {
        }
        try {
            if (fAimingPositions != null
                    && fAimingPositions.get(null) instanceof zombie.iso.Vector2[] arr
                    && arr.length > 0 && arr[0] != null) {
                if (Math.abs(arr[0].x - appliedAimX) < 1e-3f) {
                    arr[0].x = savedAimX;
                }
                if (Math.abs(arr[0].y - appliedAimY) < 1e-3f) {
                    arr[0].y = savedAimY;
                }
            }
        } catch (Throwable ignored) {
        }
    }

    /** Exit of CombatHooks.skipIsoReticle (main thread, the reticle's render): true skips the vanilla draw. */
    public static boolean skip(boolean skip) {
        gates++;
        if (skip || !ready && !detect()) {
            return skip;
        }
        try {
            IsoPlayer p = IsoPlayer.getInstance();
            if (hidesActionReticle(p)) {
                hidden++;
                actionHidden++;
                return true;
            }
            if (ViewpointBridge.state() == 1 && hides(p)) {
                hidden++;
                return true;
            }
            return false;
        } catch (Throwable t) {
            errors++;
            String message = "gate: " + t;
            if (!message.equals(status)) {
                status = message;
                System.out.println("[TWZB] Viewpoint aim ring " + message + ", the ring is drawn as before");
            }
            return skip;
        }
    }

    /** Entry of IsoReticle.render: clamps penalty-ballooned offsets, shifts isometric reticle under panic, and skips action reticles. */
    public static boolean skipIsoRender(IsoReticle r) {
        restoreIsoReticle();
        lastIsoShiftPx = 0f;
        if (!ModLua.present() || r == null) {
            return false;
        }
        try {
            IsoPlayer p = IsoPlayer.getInstance();
            if (!holdsOurWeapon(p)) {
                return false;
            }
            if (!isoFieldsChecked) {
                detectIsoFields();
            }
            if (fCurrentOffset != null && fTargetOffset != null && fMaxOffset != null && fAimPenalty != null) {
                float maxOff = fMaxOffset.getFloat(r);
                if (maxOff > 5f) {
                    float curOff = fCurrentOffset.getFloat(r);
                    float tgtOff = fTargetOffset.getFloat(r);
                    if (curOff > maxOff) {
                        fCurrentOffset.setFloat(r, maxOff);
                        offsetClamps++;
                    }
                    if (tgtOff > maxOff) {
                        fTargetOffset.setFloat(r, maxOff);
                    }
                }
                float pen = fAimPenalty.getFloat(r);
                if (pen > 20f) {
                    fAimPenalty.setFloat(r, 20f);
                }
            }
            if (!ready && !detect() && hidesActionReticle(p)) {
                hidden++;
                actionHidden++;
                return true;
            }
            if (ViewpointBridge.state() == 0 && !OldPointCompat.overhead()
                    && p != null && p == IsoPlayer.players[0] && p.isLocalPlayer() && !p.isDead()
                    && p.isAiming() && !isWeaponOrReloadAction(p)) {
                double[] ps = PanicSway.unbracedAnglesRad(p);
                if (ps[0] != 0 || ps[1] != 0) {
                    int idx = p.getIndex();
                    float curX = zombie.input.AimingReticle.getXA(idx);
                    float curY = zombie.input.AimingReticle.getYA(idx);
                    float oz = p.getAimOriginPosZ();
                    float wx = zombie.Lua.LuaManager.GlobalObject.screenToIsoX(idx, curX, curY, oz);
                    float wy = zombie.Lua.LuaManager.GlobalObject.screenToIsoY(idx, curX, curY, oz);
                    double ox = p.getAimOriginPosX(), oy = p.getAimOriginPosY();
                    double cell = TarkovBallistics.METRES_PER_CELL;
                    var rel = new TarkovBallistics.Vec3((float) ((wx - ox) * cell), 0f, (float) ((wy - oy) * cell));
                    float len = rel.length();
                    if (len < 1.5f) {
                        var fwd = p.getAimVector(new zombie.iso.Vector2());
                        float fl = fwd == null ? 0f : (float) Math.hypot(fwd.x, fwd.y);
                        float ux = fl > 1e-3f ? fwd.x / fl : 1f;
                        float uy = fl > 1e-3f ? fwd.y / fl : 0f;
                        len = 6.0f * (float) cell;
                        rel = new TarkovBallistics.Vec3(ux * len, 0f, uy * len);
                    }
                    var turned = PanicSway.turnMetric(rel.unit(), ps[0], ps[1]).times(len);
                    float nx = (float) (ox + turned.x() / cell);
                    float ny = (float) (oy + turned.z() / cell);
                    float nz = (float) (oz + turned.y() / TarkovBallistics.METRES_PER_LEVEL);
                    float tgtScreenX = zombie.Lua.LuaManager.GlobalObject.isoToScreenX(idx, nx, ny, nz);
                    float tgtScreenY = zombie.Lua.LuaManager.GlobalObject.isoToScreenY(idx, nx, ny, nz);
                    if (Float.isFinite(tgtScreenX) && Float.isFinite(tgtScreenY)) {
                        float dx = tgtScreenX - curX;
                        float dy = tgtScreenY - curY;
                        boolean wroteAny = false;
                        if (fMouseX != null && fMouseY != null) {
                            savedMouseX = fMouseX.getInt(null);
                            savedMouseY = fMouseY.getInt(null);
                            appliedMouseX = savedMouseX + Math.round(dx);
                            appliedMouseY = savedMouseY + Math.round(dy);
                            fMouseX.setInt(null, appliedMouseX);
                            fMouseY.setInt(null, appliedMouseY);
                            wroteAny = true;
                        }
                        if (fAimingPositions != null
                                && fAimingPositions.get(null) instanceof zombie.iso.Vector2[] arr
                                && arr.length > idx && arr[idx] != null) {
                            savedAimX = arr[idx].x;
                            savedAimY = arr[idx].y;
                            appliedAimX = savedAimX + dx;
                            appliedAimY = savedAimY + dy;
                            arr[idx].x = appliedAimX;
                            arr[idx].y = appliedAimY;
                            wroteAny = true;
                        }
                        if (wroteAny) {
                            isoShifted = true;
                            lastIsoShiftPx = (float) Math.hypot(dx, dy);
                        }
                    }
                }
            }
        } catch (Throwable ignored) {
        }
        return false;
    }

    static boolean holdsOurWeapon(IsoPlayer p) {
        if (p == null) {
            return false;
        }
        if (p.getPrimaryHandItem() instanceof HandWeapon w && ShotOwner.ourWeapon(p, w)) {
            return true;
        }
        return p.getSecondaryHandItem() instanceof HandWeapon w2 && ShotOwner.ourWeapon(p, w2);
    }

    /** True while the character is reloading, loading bullets, racking, checking ammo, or running a timed action. */
    public static boolean isWeaponOrReloadAction(IsoPlayer p) {
        if (p == null) {
            return false;
        }
        GripIK.Request gr = GripIK.requests.get(p);
        if (gr != null && gr.acting) {
            return true;
        }
        return observedWeaponAction(p);
    }

    static boolean observedWeaponAction(IsoPlayer p) {
        try {
            var acts = p.getCharacterActions();
            if (acts != null && !acts.isEmpty()) {
                return true;
            }
        } catch (Throwable ignored) {
        }
        try {
            if (p.getVariableBoolean("isLoading") || p.getVariableBoolean("isRacking")
                    || p.getVariableBoolean("isUnloading") || p.getVariableBoolean("TWMagCheck")
                    || p.getVariableBoolean("TWMagDrop")) {
                return true;
            }
            String util = p.getVariableString("TWWeaponUtility");
            if (util != null && !util.isEmpty() && !"firemode".equalsIgnoreCase(util)) {
                return true;
            }
            String perf = p.getVariableString("PerformingAction");
            return perf != null && !perf.isEmpty();
        } catch (Throwable ignored) {
            return false;
        }
    }

    /**
     * Suppresses vanilla IsoReticle across all views (Viewpoint 1P, Viewpoint 3P, Viewpoint overhead, and pure
     * isometric) whenever the player is reloading or running a character action while aiming/mounted with our weapon,
     * preventing un-refreshed targetAimPenalty=100 from drawing a 5x giant reticle + zoom-scaled inner circle.
     */
    public static boolean hidesActionReticle(IsoPlayer p) {
        return ModLua.present() && holdsOurWeapon(p) && isWeaponOrReloadAction(p) && !aimedManualRack(p);
    }

    static boolean aimedManualRack(IsoPlayer p) {
        return p != null && ViewpointBridge.state() != 1 && p.getPrimaryHandItem() instanceof HandWeapon w && w.isRackAfterShoot()
                && p.isAiming() && p.getVariableBoolean("isRacking") && p.getVariableBoolean("RackAiming")
                && !p.getVariableBoolean("isLoading") && !p.getVariableBoolean("isUnloading");
    }

    /**
     * ("remove the game's random spread"): firing from the hip (the game's aim state without the sights) the
     * ring is Viewpoint's spread bound - its crosshair dot wanders inside it and Viewpoint's shot would go there - but
     * our live owner fires our weapon along its bore with Tarkov ballistics (ShotOwner), so ring and dot only mislead:
     * both are skipped too (the same option; FpViewLatch.crosshair hides the dot).
     */
    static boolean hip(IsoPlayer p) {
        return FpAdsCamera.hideCrosshair && p != null && p.isAiming() && HipFireInput.aimIntent(p)
                && p.getPrimaryHandItem() != null && FpViewLatch.layer();
    }

    /**
     * At the hip (hip) Viewpoint's ring and crosshair dot are hidden only while the next shot
     * of our weapon is ours (ShotOwner.nextShotOwned: the admission of that shot, refreshed each tick) - there they are
     * the only aim of a shot Viewpoint's own spread decides. In ADS (FpAdsCamera.aiming) the option alone hides them
     * (on the players' "ADS in first person does not hide the crosshair"): the sight is
     * the aim. FpViewLatch.crosshair hides the dot by the same rule.
     */
    public static boolean hides(IsoPlayer p) {
        return FpAdsCamera.aiming(p) || hip(p) && ShotOwner.nextShotOwned();
    }

    public static String stats() {
        return "status=" + status + " gates=" + gates + " hidden=" + hidden + " actionHidden=" + actionHidden
                + " offsetClamps=" + offsetClamps + " errors=" + errors
                + " isoShiftPx=" + String.format(java.util.Locale.ROOT, "%.2f", lastIsoShiftPx)
                + " aimedRack=" + aimedManualRack(IsoPlayer.getInstance());
    }

    public static void reset() {
        restoreIsoReticle();
        lastIsoShiftPx = 0f;
        gates = hidden = actionHidden = offsetClamps = errors = 0;
    }

    @Patch(className = "viewpoint.CombatHooks", methodName = "skipIsoReticle")
    public static class Gate {
        @Patch.OnExit
        public static void exit(@Patch.Return(readOnly = false) boolean skip) {
            skip = FpAimRing.skip(skip);
        }
    }

    @Patch(className = "zombie.iso.sprite.IsoReticle", methodName = "render")
    public static class IsoGate {
        @Patch.OnEnter(skipOn = true)
        public static boolean enter(@Patch.This IsoReticle r) {
            return FpAimRing.skipIsoRender(r);
        }
    }
}
