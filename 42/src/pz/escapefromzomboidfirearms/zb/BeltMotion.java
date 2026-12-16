package pz.escapefromzomboidfirearms.zb;

import java.lang.ref.WeakReference;
import zombie.core.skinnedmodel.model.Model;
import zombie.core.skinnedmodel.model.ModelInstance;

/** The box and its links stay one draw. Cartridge children follow the same sample. */
final class BeltMotion {
    final BeltPoseData.Box data;
    final String fedMesh;
    final Model[] samples;
    boolean ready;
    WeakReference<ModelInstance> mounted;
    Model rest;
    int phase = -1;
    long firedAt, frames, nextIdleCheck;

    BeltMotion(BeltPoseData.Box data) {
        this.data = data;
        samples = new Model[data.rounds().length];
        fedMesh = "TW/Belt/" + data.tpl() + "_fed";
    }

    void restore() {
        ModelInstance box = mounted == null ? null : mounted.get();
        if (box != null && phase >= 0 && box.model == samples[phase]) box.model = rest;
        phase = -1;
    }

    void update(ModelInstance root, double rpm) {
        long now = System.nanoTime();
        double cycle = (now - firedAt) * rpm / 60e9;
        if (firedAt != 0 && (rpm <= 0 || cycle >= 1)) {
            restore();
            firedAt = 0;
        }
        if (firedAt == 0) {
            if (ready || now < nextIdleCheck) return;
            // Empty and detached boxes have no fed model. Retry warm-up without walking the weapon every tick.
            nextIdleCheck = now + 250_000_000L;
        }
        if (root == null || root.sub == null || rpm <= 0) {
            restore();
            return;
        }
        ModelInstance box = mounted == null ? null : mounted.get();
        if (box == null || box.parent != root || !root.sub.contains(box) || box.modelScript == null
                || !fedMesh.equals(box.modelScript.getMeshName()) || box.model != (phase < 0 ? rest : samples[phase])) {
            restore();
            box = null;
            for (int i = 0; i < root.sub.size(); i++) {
                ModelInstance child = root.sub.get(i);
                if (child != null && child.modelScript != null && fedMesh.equals(child.modelScript.getMeshName())) {
                    box = child;
                    break;
                }
            }
            if (box == null || box.model == null) { mounted = null; return; }
            mounted = new WeakReference<>(box);
            rest = box.model;
            ready = false;
            java.util.Arrays.fill(samples, null);
        }
        if (!ready) {
            ready = true;
            for (int i = 0; i < samples.length; i++) {
                if (samples[i] == null) samples[i] = MovingWeaponParts.loaded("Belt_" + data.tpl() + "_" + i, box.modelScript.getShaderName());
                if (samples[i] == null) ready = false;
            }
        }
        if (firedAt == 0) return;
        int next = (int) Math.round(cycle * (samples.length + 1)) - 1;
        if (next < 0 || next >= samples.length) { restore(); return; }
        if (samples[next] != null && next != phase) {
            box.model = samples[next];
            phase = next;
            frames++;
        }
    }

    double[] round(ModelInstance child) {
        if (phase < 0 || mounted == null || child.parent != mounted.get()) return null;
        String anchor = child.attachmentNameParent;
        if (anchor == null || !anchor.startsWith("tw_round_")) return null;
        int index = 0;
        for (int i = 9; i < anchor.length(); i++) {
            int digit = anchor.charAt(i) - '0';
            if (digit < 0 || digit > 9 || index >= data.rounds()[phase].length) return null;
            index = index * 10 + digit;
        }
        return index > 0 && index <= data.rounds()[phase].length ? data.rounds()[phase][index - 1] : null;
    }
}
