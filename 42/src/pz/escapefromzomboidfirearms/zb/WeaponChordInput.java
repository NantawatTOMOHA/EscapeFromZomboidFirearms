package pz.escapefromzomboidfirearms.zb;

import me.zed_0xff.zombie_buddy.Patch;
import zombie.characters.IsoPlayer;
import zombie.characters.component.CharacterInputComponent;
import zombie.input.GameKeyboard;

/** A claimed keyboard press cannot become an ordinary rack or reload when its modifier is released first. */
public final class WeaponChordInput {
    private record Press(IsoPlayer player, int key) { }
    private static volatile Press rack, reload;

    private WeaponChordInput() { }

    static void claim(IsoPlayer player, int key, boolean blockReload, boolean blockRack) {
        if (player == null || !player.isLocalPlayer() || key <= 0 || key >= 256) return;
        Press press = new Press(player, key);
        if (blockReload) reload = press;
        if (blockRack) rack = press;
    }

    static boolean button(boolean original, boolean sameInput, boolean keyDown) {
        return original && !(sameInput && keyDown);
    }

    public static boolean buttonDown(CharacterInputComponent input, boolean original, boolean rackButton) {
        Press press = rackButton ? rack : reload;
        if (press == null || press.player.getCharacterInputComponent() != input) return original;
        if (!GameKeyboard.isKeyDownRaw(press.key)) {
            if (rackButton) rack = null;
            else reload = null;
            return original;
        }
        return button(original, true, true);
    }

    @Patch(className = "zombie.characters.component.CharacterInputComponent", methodName = "isReloadWeaponButtonDownInternal", strictMatch = true)
    public static class Reload {
        @Patch.OnExit
        public static void exit(@Patch.This CharacterInputComponent input, @Patch.Return(readOnly = false) boolean result) {
            result = WeaponChordInput.buttonDown(input, result, false);
        }
    }

    @Patch(className = "zombie.characters.component.CharacterInputComponent", methodName = "isRackFirearmButtonDownInternal", strictMatch = true)
    public static class Rack {
        @Patch.OnExit
        public static void exit(@Patch.This CharacterInputComponent input, @Patch.Return(readOnly = false) boolean result) {
            result = WeaponChordInput.buttonDown(input, result, true);
        }
    }
}
