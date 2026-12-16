package pz.escapefromzomboidfirearms.zb;

import me.zed_0xff.zombie_buddy.Patch;

/**
 * The advices on Viewpoint and on the game's aim input (optional; allowed by the user with the bridge
 * guard). Without Viewpoint the Viewpoint class never loads and ZombieBuddy never applies
 * the first advice; with Viewpoint the advice body only calls our pass, which does nothing unless
 * ViewpointBridge verified every member it uses. The input advices use the local ADS owner's state.
 */
public class PatchViewpoint {
    /**
     * WorldRenderer.drawWeather (render thread, inside Viewpoint's frame: the
     * scene, its translucent parts and the weather are in its HDR target, the
     * fog, bloom, exposure, tone, anti-aliasing and upscaling are still to
     * come): the mod's effects of this frame into that target (ViewpointPass).
     * No arguments are bound, so any signature of the method takes it.
     */
    @Patch(className = "viewpoint.render.WorldRenderer", methodName = "drawWeather")
    public static class AfterWeather {
        @Patch.OnExit
        public static void exit() {
            ViewpointPass.afterWeather();
        }
    }

    /**
     * CharacterInputComponent.updateToggleToAim (main thread, every frame of a player's input): the game's own
     * "toggle to aim" handler. With that option on it is the player's; with it off the handler is muted and its
     * only effect is setForceAim(false) - which would clear the aim the third-person aim keeps latched after
     * the right mouse button is released. The first-person toggle also skips the game's handler for the local
     * input it owns, so a long mouse hold cannot run the game's separate toggle on release.
     */
    @Patch(className = "zombie.characters.component.CharacterInputComponent", methodName = "updateToggleToAim")
    public static class AimLatch {
        @Patch.OnEnter(skipOn = true)
        public static boolean enter(@Patch.This Object input) {
            return ViewpointBridge.holdsAim(input);
        }
    }

    @Patch(className = "zombie.characters.component.CharacterInputComponent", methodName = "isAimKeyDown")
    public static class FirstPersonAim {
        @Patch.OnExit
        public static void exit(@Patch.This Object input, @Patch.Return(readOnly = false) boolean down) {
            down = ViewpointBridge.controlledAim(input, down);
        }
    }

    @Patch(className = "zombie.characters.component.CharacterInputComponent", methodName = "isPrecisionAimKeyDown")
    public static class FirstPersonPrecisionAim {
        @Patch.OnExit
        public static void exit(@Patch.This Object input, @Patch.Return(readOnly = false) boolean down) {
            down = ViewpointBridge.controlledAim(input, down);
        }
    }
}
