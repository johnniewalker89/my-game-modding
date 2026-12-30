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
    )) {
        [pscustomobject]@{
            debugName = 'TheCollector_Vehicle'
            itemRewards = @([pscustomobject]@{ itemType = 'vehicle'; name = $trade.ship })
            haulingOrders = @([pscustomobject]@{ resource = $trade.resource; minAmount = $trade.count; maxAmount = $trade.count })
        }
    }
    return [pscustomobject]@{ Version = '5.0.0-live.13486822'; Data = [pscustomobject]@{
        contracts = $contracts
        resourcePools = [pscustomobject]@{
            pure = @{ name = 'Carinite (Pure)' }
            sample = @{ name = 'Metamaterial Test #188' }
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
    items_commodities_carinite_pure = 'Carinite (Pure)'
    items_commodities_carinite_pure_desc = 'Pure\n\n<EM4>Wikelo заказы:</EM4>\n- 3/4 на F8C\n\nКрафт: Test'
    items_commodities_valakkarfang_apex = 'Valakkar Fang (Apex) '
    items_commodities_valakkarfang_desc = 'Fang'
    items_commodities_elespo = 'Elespo'
    items_commodities_elespo_desc = 'Ore'
}
$null = Set-SCQuestWikeloItemHints -Values $values
$pure = $values.items_commodities_carinite_pure_desc
$fang = $values.items_commodities_valakkarfang_desc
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
)
ConvertTo-SCEnglishGameText -Operations $operations
if ($operations[0].NewValue -notlike '*Wikelo orders*Wikelo · Crafting Metamaterial Test #188*10 for Drake*' -or
    $operations[1].NewValue -notlike '*Per craft: Elespo 4 SCU or Valakkar Fang (Apex) ×4*40 for Drake*') {
    throw 'English Wikelo translation is incomplete.'
}
$null = Set-SCQuestWikeloItemHints -Values $values
if ($pure -cne $values.items_commodities_carinite_pure_desc -or $fang -cne $values.items_commodities_valakkarfang_desc) {
    throw 'Repeated application changed Wikelo hints.'
}
$null = Set-SCQuestWikeloItemHints -Values $values -Enable:$false
if ($values.items_commodities_carinite_pure_desc -cne 'Pure\n\nКрафт: Test' -or $values.items_commodities_valakkarfang_desc -cne 'Fang') {
    throw 'Disabling Wikelo must remove only its own sections.'
}
Write-Host 'PASS: Wikelo direct and crafting orders, variants, alternatives, English, repeat and cleanup.'
