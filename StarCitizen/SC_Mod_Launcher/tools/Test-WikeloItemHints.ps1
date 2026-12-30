$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'shared\SC_Localization_Core.ps1')
. (Join-Path $root 'shared\SC_English_Game_Text.ps1')
. (Join-Path $root 'modules\mining\module.ps1')
. (Join-Path $root 'modules\quest\module.ps1')

function Get-SCQuestScmdbData {
    $contracts = foreach ($trade in @(
        @{ ship = 'F8C Wikelo War Special'; resource = 'pure'; count = 4 }
        @{ ship = 'F8C Wikelo Sneak Special'; resource = 'pure'; count = 3 }
        @{ ship = 'Drake Ironclad Assault Wikelo War Special'; resource = 'sample'; count = 10 }
        @{ ship = 'Idris-P'; resource = 'pearlAAA'; count = 30 }
        @{ ship = 'Guardian'; resource = 'pearlAA'; count = 15 }
        @{ ship = 'RAFT'; resource = 'juvenile'; count = 20 }
        @{ ship = 'Idris-P'; resource = 'apex'; count = 50 }
        @{ ship = 'RAFT'; resource = 'adult'; count = 10 }
        @{ ship = 'Polaris'; resource = 'carinite'; count = 20 }
    )) {
        [pscustomobject]@{
            debugName = 'TheCollector_Vehicle'
            itemRewards = @([pscustomobject]@{ itemType = 'vehicle'; name = $trade.ship })
            haulingOrders = @([pscustomobject]@{ resource = $trade.resource; minAmount = $trade.count; maxAmount = $trade.count })
        }
    }
    # Real SCMDB shapes: inconsistent debug names, a missing vehicle name and a reward bundle.
    $contracts += @(
        [pscustomobject]@{
            contractorNameKey = '@TheCollector_From'; debugName = 'TheColllector_Vehicle_Ground_ATLS_OrangeNGrey'
            itemRewards = @(@{ itemType = 'vehicle'; name = 'ATLS Orange Line' })
            haulingOrders = @([pscustomobject]@{ resource = 'quant'; minSCU = 36; maxSCU = 36 })
        }
        [pscustomobject]@{
            contractorName = 'Wikelo'; debugName = 'TheCollector_Vehicle_Ground_Ursa_Medical'
            itemRewards = @(@{ entityClass = '6b621d46-86d6-4f5a-835f-b98242c51876'; name = $null })
            haulingOrders = @([pscustomobject]@{ resource = 'ore'; minAmount = 20; maxAmount = 20 })
        }
        [pscustomobject]@{
            contractorName = 'Wikelo'; debugName = 'TheCollector_Vehicle_Small_Kruger_Wolf'
            itemRewards = @(@{ itemType = 'vehicle'; name = 'Kruger L-21 Wolf Wikelo Sneak Special' })
            haulingOrders = @([pscustomobject]@{ resource = 'metal'; minAmount = 10; maxAmount = 10 })
        }
        [pscustomobject]@{
            contractorName = 'Wikelo'; debugName = 'TheCollector_Vehicle_Small_Kruger_Wolf_Unique'
            itemRewards = @(@{ type = 'weighted_choice'; groups = @(@{ probability = 1.0; items = @(
                @{ itemType = 'armor'; name = 'Helmet' }
                @{ itemType = 'vehicle'; name = 'Kruger L-21 Wolf Wikelo War Special' }
            ) }) })
            haulingOrders = @([pscustomobject]@{ resource = 'coin'; minAmount = 5; maxAmount = 5 })
        }
        [pscustomobject]@{
            contractorName = 'Other'; debugName = 'TheCollector_Unrelated'
            itemRewards = @(@{ itemType = 'vehicle'; name = 'Other' })
            haulingOrders = @([pscustomobject]@{ resource = 'metal'; minAmount = 99 })
        }
        [pscustomobject]@{
            contractorName = 'Wikelo'; debugName = 'TheCollector_Vehicle_Chance'
            itemRewards = @(@{ type = 'weighted_choice'; groups = @(@{ probability = 0.5; items = @(
                @{ itemType = 'vehicle'; name = 'Unconfirmed vehicle' }
            ) }) })
            haulingOrders = @([pscustomobject]@{ resource = 'metal'; minAmount = 99 })
        }
        [pscustomobject]@{
            contractorName = 'Wikelo'; debugName = 'TheCollector_Vehicle_Ground_Ursa_Medical'
            itemRewards = @(@{ name = $null; entityClass = 'unresolved' })
            haulingOrders = @([pscustomobject]@{ resource = 'metal'; minAmount = 99 })
        }
    )
    return [pscustomobject]@{ Version = '5.0.0-live.13486822'; Data = [pscustomobject]@{
        contracts = $contracts
        resourcePools = [pscustomobject]@{
            pure = @{ name = 'Carinite (Pure)' }
            carinite = @{ name = 'Carinite' }
            sample = @{ name = 'Metamaterial Test #188' }
            pearlAA = @{ name = 'Irradiated Valakkar Pearl (Grade AA)' }
            pearlAAA = @{ name = 'Irradiated Valakkar Pearl (Grade AAA)' }
            adult = @{ name = 'Irradiated Valakkar Fang (Adult)' }
            apex = @{ name = 'Irradiated Valakkar Fang (Apex)' }
            juvenile = @{ name = 'Irradiated Valakkar Fang (Juvenile)' }
            quant = @{ name = 'Quantainium' }
            ore = @{ name = 'Jaclium (Ore)' }
            metal = @{ name = 'Vanduul Metal' }
            coin = @{ name = 'Wikelo Favor' }
        }
    }}
}

function Read-SCCraftingCatalog {
    param([string]$CacheKey)
    if ($CacheKey -ne '5.0.0-live.13486822') { throw 'Wrong recipe cache selected.' }
    $slots = @(
        @{ options = @(@{ type = 'item'; itemName = 'Carinite (Pure)'; quantity = 1 }) }
        @{ options = @(
            @{ type = 'resource'; resourceName = 'Elespo'; quantity = 4 }
            @{ type = 'item'; itemName = 'Valakkar Fang (Apex)'; quantity = 4 }
        ) }
    )
    $recipe = @{ gear = 'missionitems'; productName = 'Metamaterial Test #188'; tiers = @(@{ slots = $slots }) }
    return @{ blueprintData = @{ blueprints = @($recipe) } }
}

$values = @{
    TheCollector_ShipMod_URSA_Medivac_VehicleName = 'RSI Ursa Medivac Wikelo Special'
    TheCollector_Coin_Name = 'Wikelo Favor'
    TheCollector_Coin_Desc = 'Coin'
    items_commodities_quantainium = 'Quantainium'
    items_commodities_quantainium_desc = 'Quant\n '
    items_commodities_quantainium_raw = 'Quantainium (Raw)'
    items_commodities_quantainium_raw_desc = 'Raw'
    items_commodities_jaclium_ore = 'Jaclium (Ore)'
    items_commodities_jaclium_ore_des = 'Ore'
    item_NameCarryable_1H_CY_armor_vanduul_1_b = 'Vanduul Metal'
    item_DescCarryable_1H_CY_armor_vanduul_1_b = 'Metal'
    items_commodities_carinite_pure = 'Carinite (Pure)'
    items_commodities_carinite = 'Carinite'
    items_commodities_carinite_desc = 'Mineral'
    items_commodities_carinite_raw = 'Carinite (Raw)'
    items_commodities_carinite_pure_desc = 'Pure\n\n<EM4>Wikelo заказы:</EM4>\n- 3/4 на F8C\n\nКрафт: Test'
    items_commodities_valakkarfang_apex = 'Valakkar Fang (Apex) '
    items_commodities_valakkarfang_desc = 'Fang'
    items_commodities_valakkarpearl_apex_irradiated_tier1 = 'Irradiated Valakkar Pearl (Grade AAA)'
    items_commodities_valakkarpearl_apex_irradiated_tier2 = 'Irradiated Valakkar Pearl (Grade AA)'
    items_commodities_valakkarpearl_apex_irradiated_tier3 = 'Irradiated Valakkar Pearl (Grade A)'
    items_commodities_valakkarpearl_irradiated_desc = 'Pearl\n\n<EM4>Заказы Wikelo</EM4>\n- 15 на Guardian\n- 30 на Idris-P\n\nКрафт: Test'
    items_commodities_valakkarfang_juvenile_irradiated = 'Irradiated Valakkar Fang (Juvenile)'
    items_commodities_valakkarfang_adult_irradiated = 'Irradiated Valakkar Fang (Adult)'
    items_commodities_valakkarfang_apex_irradiated = 'Irradiated Valakkar Fang (Apex)'
    items_commodities_valakkarfang_irradiated_desc = 'Irradiated fang'
    items_commodities_elespo = 'Elespo'
    items_commodities_elespo_desc = 'Ore'
}
$null = Set-SCQuestWikeloItemHints -Values $values
if ($values.items_commodities_carinite_desc -cne 'Mineral\n\n<EM4>Заказы Wikelo</EM4>\n<EM4>[Carinite]</EM4>\n- 20 на Polaris' -or
    $values.ContainsKey('items_commodities_carinite_raw_desc')) {
    throw 'Only the requested Carinite variant should be identified.'
}
if ($values.items_commodities_quantainium_desc -cne 'Quant\n \n\n<EM4>Заказы Wikelo</EM4>\n- 36 SCU на ATLS Orange Line' -or
    $values.items_commodities_quantainium_raw_desc -cne 'Raw') {
    throw 'Missing ATLS order, wrong SCU volume or spillover onto raw material.'
}
if ($values.items_commodities_jaclium_ore_des -cne 'Ore\n\n<EM4>Заказы Wikelo</EM4>\n- 20 на RSI Ursa Medivac') {
    throw 'Missing confirmed Ursa reward.'
}
if ($values.item_DescCarryable_1H_CY_armor_vanduul_1_b -cne 'Metal\n\n<EM4>Заказы Wikelo</EM4>\n- 10 на Kruger L-21 Wolf (Sneak)' -or
    $values.TheCollector_Coin_Desc -cne 'Coin') {
    throw 'Wrong Wolf variant, unrelated vehicle or leaked Favor requirement.'
}
if ((Get-SCQuestWikeloOrderAmountLabel -Order ([pscustomobject]@{ minSCU = 1.5; maxSCU = 3 })) -cne '1.5-3 SCU' -or
    (Get-SCQuestWikeloOrderAmountLabel -Order ([pscustomobject]@{ minAmount = 0; maxAmount = 0; maxSCU = 8 })) -cne '8 SCU' -or
    (Get-SCQuestWikeloOrderAmountLabel -Order ([pscustomobject]@{ minAmount = 1; maxAmount = 0; minSCU = 8 })) -cne '1') {
    throw 'SCU ranges and unit counts must stay distinct.'
}
$pure = $values.items_commodities_carinite_pure_desc
$fang = $values.items_commodities_valakkarfang_desc
$pearl = $values.items_commodities_valakkarpearl_irradiated_desc
$irradiatedFang = $values.items_commodities_valakkarfang_irradiated_desc
if ($pearl -cne 'Pearl\n\n<EM4>Заказы Wikelo</EM4>\n<EM4>[Grade AA]</EM4>\n- 15 на Guardian\n<EM4>[Grade AAA]</EM4>\n- 30 на Idris-P\n\nКрафт: Test') {
    throw "Pearl orders must identify the required grade: $pearl"
}
if ($irradiatedFang -cne 'Irradiated fang\n\n<EM4>Заказы Wikelo</EM4>\n<EM4>[Adult]</EM4>\n- 10 на RAFT\n<EM4>[Apex]</EM4>\n- 50 на Idris-P\n<EM4>[Juvenile]</EM4>\n- 20 на RAFT') {
    throw "Fang orders must distinguish separate requirements for the same ship: $irradiatedFang"
}
$single = $values.Clone()
$single.Remove('items_commodities_valakkarpearl_apex_irradiated_tier2')
$null = Set-SCQuestWikeloItemHints -Values $single
if ($single.items_commodities_valakkarpearl_irradiated_desc -cne 'Pearl\n\n<EM4>Заказы Wikelo</EM4>\n<EM4>[Grade AAA]</EM4>\n- 30 на Idris-P\n\nКрафт: Test') {
    throw 'A single remaining grade still shares its description with other grades.'
}
$shared = Format-SCQuestWikeloItemHintBlock -Entries @(
    @{ Name = 'Sample B'; Ships = @{ RAFT = 2 }; Crafts = @{} }
    @{ Name = 'Sample A'; Ships = @{ RAFT = 1 }; Crafts = @{} }
)
if ($shared -cne '<EM4>Заказы Wikelo</EM4>\n<EM4>[Sample A]</EM4>\n- 1 на RAFT\n<EM4>[Sample B]</EM4>\n- 2 на RAFT') {
    throw 'Other shared descriptions must show distinct item names.'
}
if ($pure -cne 'Pure\n\n<EM4>Заказы Wikelo</EM4>\n- 3 на F8C (Sneak)\n- 4 на F8C (War)\n\n<EM4>Wikelo · Крафт Metamaterial Test #188</EM4>\n- 10 на Drake Ironclad Assault\n\nКрафт: Test') {
    throw "Unexpected direct and crafting orders: $pure"
}
if ($fang -cne 'Fang\n\n<EM4>Wikelo · Крафт Metamaterial Test #188</EM4>\nНа один крафт: Elespo 4 SCU или Valakkar Fang (Apex) ×4\n- 40 на Drake Ironclad Assault') {
    throw "Unexpected crafting alternative: $fang"
}
if ($values.items_commodities_elespo_desc -cne 'Ore') { throw 'Bulk resources must not receive crafting orders.' }
if ((Remove-SCMiningWikeloItemHintBlock -Value $pure) -cne 'Pure\n\nКрафт: Test') { throw 'Mining removed unrelated text.' }
$mining = [pscustomobject]@{
    ModuleId = 'mining'; Key = 'pure'; OriginalValue = 'Pure'; NewValue = 'Pure\n\nКрафт: Test'
    OwnedMarkers = @('SCMDB_ITEM_CRAFT_HINT')
}
$quest = [pscustomobject]@{
    ModuleId = 'quest'; Key = 'pure'; OriginalValue = 'Pure'; NewValue = $pure
    OwnedMarkers = @('SCMDB_WIKELO_ITEM_HINT')
}
$merged = @(Merge-SCComposableModuleOperations -Operations @($mining, $quest))
if ($merged.Count -ne 1 -or $merged[0].NewValue -cne $pure) { throw 'The combined pass reordered Wikelo and crafting.' }
$operations = @(
    [pscustomobject]@{ OriginalValue = 'Pure'; NewValue = $pure }
    [pscustomobject]@{ OriginalValue = 'Fang'; NewValue = $fang }
    [pscustomobject]@{ OriginalValue = 'Pearl'; NewValue = $pearl }
    [pscustomobject]@{ OriginalValue = 'Irradiated fang'; NewValue = $irradiatedFang }
    [pscustomobject]@{ OriginalValue = 'Quant'; NewValue = $values.items_commodities_quantainium_desc }
    [pscustomobject]@{ OriginalValue = 'Ore'; NewValue = $values.items_commodities_jaclium_ore_des }
    [pscustomobject]@{ OriginalValue = 'Metal'; NewValue = $values.item_DescCarryable_1H_CY_armor_vanduul_1_b }
)
ConvertTo-SCEnglishGameText -Operations $operations
if ($operations[4].NewValue -cne 'Quant\n \n\n<EM4>Wikelo orders</EM4>\n- 36 SCU for ATLS Orange Line' -or
    $operations[5].NewValue -cne 'Ore\n\n<EM4>Wikelo orders</EM4>\n- 20 for RSI Ursa Medivac' -or
    $operations[6].NewValue -cne 'Metal\n\n<EM4>Wikelo orders</EM4>\n- 10 for Kruger L-21 Wolf (Sneak)') {
    throw 'English vehicle orders must retain SCU, Ursa and Wolf variant information.'
}
if ($operations[0].NewValue -notlike '*Wikelo orders*Wikelo · Crafting Metamaterial Test #188*10 for Drake*' -or
    $operations[1].NewValue -notlike '*Per craft: Elespo 4 SCU or Valakkar Fang (Apex) ×4*40 for Drake*') {
    throw 'English Wikelo translation is incomplete.'
}
if ($operations[2].NewValue -cne 'Pearl\n\n<EM4>Wikelo orders</EM4>\n<EM4>[Grade AA]</EM4>\n- 15 for Guardian\n<EM4>[Grade AAA]</EM4>\n- 30 for Idris-P\n\nCrafting: Test' -or
    $operations[3].NewValue -cne 'Irradiated fang\n\n<EM4>Wikelo orders</EM4>\n<EM4>[Adult]</EM4>\n- 10 for RAFT\n<EM4>[Apex]</EM4>\n- 50 for Idris-P\n<EM4>[Juvenile]</EM4>\n- 20 for RAFT') {
    throw 'English variant labels do not match the inventory names and orders.'
}
if ((Remove-SCMiningWikeloItemHintBlock -Value $operations[2].NewValue) -cne 'Pearl\n\nCrafting: Test') {
    throw 'The English grouped order must be removed as one block.'
}
$null = Set-SCQuestWikeloItemHints -Values $values
if ($pure -cne $values.items_commodities_carinite_pure_desc -or $fang -cne $values.items_commodities_valakkarfang_desc -or
    $pearl -cne $values.items_commodities_valakkarpearl_irradiated_desc -or $irradiatedFang -cne $values.items_commodities_valakkarfang_irradiated_desc) {
    throw 'Repeated application changed Wikelo hints.'
}
$null = Set-SCQuestWikeloItemHints -Values $values -Enable:$false
if ($values.items_commodities_quantainium_desc -cne 'Quant\n ') {
    throw 'Disabling Wikelo must preserve original trailing spaces and encoded line breaks.'
}
if ($values.items_commodities_carinite_pure_desc -cne 'Pure\n\nКрафт: Test' -or $values.items_commodities_valakkarfang_desc -cne 'Fang' -or
    $values.items_commodities_valakkarpearl_irradiated_desc -cne 'Pearl\n\nКрафт: Test' -or $values.items_commodities_valakkarfang_irradiated_desc -cne 'Irradiated fang') {
    throw 'Disabling Wikelo must remove only its own sections.'
}
Write-Host 'PASS: Wikelo vehicle rewards, SCU, variants, direct and crafting orders, English, repeat and cleanup.'
