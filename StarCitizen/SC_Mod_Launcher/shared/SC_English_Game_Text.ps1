function ConvertTo-SCEnglishGameText {
    param([object[]]$Operations)

    $translations = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'english-game-text.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $dictionary = New-Object 'System.Collections.Generic.Dictionary[string,string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $translations.PSObject.Properties) {
        $dictionary.Add($entry.Name, [string]$entry.Value)
    }

    # Match the longest label first and never replace a substring inside a Cyrillic word.
    $terms = @($dictionary.Keys | Sort-Object -Property Length -Descending | ForEach-Object { [regex]::Escape($_) })
    $matcher = [regex]::new(
        '(?<!\p{IsCyrillic})(?:' + ($terms -join '|') + ')(?!\p{IsCyrillic})',
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::CultureInvariant)
    $replace = [System.Text.RegularExpressions.MatchEvaluator] { param($match) $dictionary[$match.Value] }
    $cyrillic = [regex]'\p{IsCyrillic}+(?:[ /-]\p{IsCyrillic}+)*'
    $missing = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

    foreach ($operation in $Operations) {
        $value = [string]$operation.NewValue
        if (-not $cyrillic.IsMatch($value)) { continue }

        $original = [string]$operation.OriginalValue
        if ($cyrillic.IsMatch($original)) {
            # Keep any Cyrillic already present in the stock English string.
            $start = $value.IndexOf($original, [System.StringComparison]::Ordinal)
            if ($start -lt 0) {
                throw "English game text cannot distinguish stock text from new hints on key '$($operation.Key)'."
            }
            $before = $matcher.Replace($value.Substring(0, $start), $replace)
            $after = $matcher.Replace($value.Substring($start + $original.Length), $replace)
            $operation.NewValue = $before + $original + $after
            $translated = $before + [Environment]::NewLine + $after
        }
        else {
            $translated = $matcher.Replace($value, $replace)
            $operation.NewValue = $translated
        }

        foreach ($match in $cyrillic.Matches($translated)) {
            [void]$missing.Add($match.Value)
        }
    }

    if ($missing.Count -gt 0) {
        throw ('Missing English in-game translations: ' + (($missing | Sort-Object | Select-Object -First 40) -join ', '))
    }
}
