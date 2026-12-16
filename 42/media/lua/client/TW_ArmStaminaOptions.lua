-- Local presentation and arm stamina options; gameplay does not depend on HUD visibility.
require('TW_Tactical')
local options=PZAPI.ModOptions:getOptions('EscapeFromZomboidFirearms')
options:addTickBox('ArmStaminaBar',getText('UI_TW_ArmStaminaBar'),true,getText('UI_TW_ArmStaminaBar_tooltip'))
options:addSlider('ArmStaminaMultiplier',getText('UI_TW_ArmStaminaMultiplier'),1,5,.25,1)
return options
