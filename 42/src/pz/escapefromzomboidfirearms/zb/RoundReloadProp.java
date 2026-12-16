package pz.escapefromzomboidfirearms.zb;

import java.lang.ref.WeakReference;
import java.util.WeakHashMap;
import me.zed_0xff.zombie_buddy.Exposer;
import zombie.characters.IsoGameCharacter;
import zombie.core.skinnedmodel.ModelManager;
import zombie.core.skinnedmodel.model.ModelInstance;
import zombie.inventory.types.HandWeapon;
import zombie.scripting.ScriptManager;

/** The cartridge on Prop2. Replacing it must not rebuild the weapon on Prop1. */
@Exposer.LuaClass(name = "TWRoundReloadPropNative")
public final class RoundReloadProp {
    private static final WeakHashMap<IsoGameCharacter, Held> active = new WeakHashMap<>();
    private record Held(HandWeapon gun, String model, WeakReference<ModelInstance> instance) {}
    private static String last = "idle";

    private RoundReloadProp() {}

    public static boolean show(IsoGameCharacter character, HandWeapon gun, String model) {
        last = "invalid-item";
        if (character == null || gun == null || character.getPrimaryHandItem() != gun || character.isDead()
                || model == null || !model.startsWith("EscapeFromZomboidFirearms.")) return false;
        Held old = active.get(character);
        if (old != null && old.gun() == gun && old.model().equals(model) && present(character, old)) return true;
        if (old != null) clear(character, old.gun());
        last = "occupied";
        if (character.secondaryHandModel != null) return false;
        var script = ScriptManager.instance.getModelScript(model);
        var manager = ModelManager.instance;
        var slot = equippedSlot(character);
        last = script == null ? "missing-script" : "missing-slot";
        if (script == null || slot == null || slot.model == null) return false;

        ModelInstance instance = manager.addStatic(slot, script.getMeshName(), script.getTextureName(),
                "Bip01_Prop2", script.getShaderName());
        last = "missing-instance";
        if (instance == null) return false;
        instance.applyModelScriptScale(model);
        character.secondaryHandModel = instance;
        active.put(character, new Held(gun, model, new WeakReference<>(instance)));
        last = "shown";
        return true;
    }

    private static boolean present(IsoGameCharacter character, Held held) {
        ModelInstance instance = held.instance().get();
        var slot = equippedSlot(character);
        return instance != null && character.secondaryHandModel == instance && slot != null
                && instance.getOwner() == slot && slot.sub.contains(instance)
                && held.model().equals(ReloadVisualProbe.name(instance));
    }

    public static void clear(IsoGameCharacter character, HandWeapon gun) {
        Held held = active.get(character);
        if (held == null || held.gun() != gun) return;
        active.remove(character);
        if (!present(character, held)) return;
        ModelInstance instance = held.instance().get();
        var manager = ModelManager.instance;
        var slot = equippedSlot(character);
        character.secondaryHandModel = null;
        slot.sub.remove(instance);
        if (slot.model != null) slot.model.sub.remove(instance);
        manager.resetModelInstanceRecurse(instance, slot);
        last = "cleared";
    }

    public static String status() { return last; }

    static boolean isActive(IsoGameCharacter character) {
        if (character == null) return false;
        Held held = active.get(character);
        return held != null && present(character, held);
    }

    static String activeModel(IsoGameCharacter character) {
        if (character == null) return null;
        Held held = active.get(character);
        return held != null && present(character, held) ? held.model() : null;
    }

    private static ModelManager.ModelSlot equippedSlot(IsoGameCharacter character) {
        var sprite = character.getLegsSprite();
        var slot = sprite == null ? null : sprite.modelSlot;
        return slot != null && slot.character == character && slot.active && !slot.remove ? slot : null;
    }

    /** Native equipment changes may independently recreate both hands during one of our show windows. */
    static void handsBuilt(IsoGameCharacter character) {
        Held held = active.get(character);
        if (held == null || present(character, held)) return;
        active.remove(character);
        if (character.getVariableBoolean("isLoading") || character.getVariableBoolean("isUnloading")) {
            show(character, held.gun(), held.model());
        }
    }
}
