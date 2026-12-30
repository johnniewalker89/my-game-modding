# One description may have direct orders, crafting orders or both. Keep unrelated paragraphs intact.
$script:SCWikeloSection = [regex]'(?s)(?:^|\\n\\n)<EM\d>(?:Wikelo[- ]заказы:?|Заказы Wikelo:?|Wikelo orders:?|Wikelo · (?:Крафт|Crafting) [^<\\]+)</EM\d>.*?(?=\\n\\n|$)'

function Get-SCWikeloItemHintBlock {
    param([AllowEmptyString()][string]$Value)

    return ($script:SCWikeloSection.Matches([string]$Value).Value -join '')
}

function Remove-SCWikeloItemHintBlock {
    param([AllowEmptyString()][string]$Value)

    return $script:SCWikeloSection.Replace([string]$Value, '')
}

function Set-SCWikeloItemHintBlock {
    param([AllowEmptyString()][string]$Value, [string]$Block)

    # Keep stock spaces and encoded line breaks so disabling the hint is lossless.
    $clean = Remove-SCWikeloItemHintBlock -Value $Value
    if ([string]::IsNullOrWhiteSpace($Block)) { return $clean }

    # Use the same order whether mining and quests both wrote this key or only quests did.
    $next = [regex]::Match($clean, '(?:^|\\n\\n)(?:<EM[1-5]>)?(?:Крафт:|Базовые ТТХ|ТТХ \(Erkul\)|Crafting:|Base stats)')
    $insertAt = if ($next.Success) { $next.Index } else { $clean.Length }
    $base = $clean.Substring(0, $insertAt)
    $hints = $clean.Substring($insertAt) -replace '^(?:\\n)+', ''
    $orders = $Block -replace '^(?:\\n)+', ''
    $sections = @($base, $orders, $hints) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    return ($sections -join '\n\n')
}
