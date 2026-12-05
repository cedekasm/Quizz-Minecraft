<#
  Quiz des Blocs - génération de la banque de questions.
  1. Claude CLI écrit des questions pour chaque thème et chaque niveau (sans aucun outil : il ne peut qu'écrire).
  2. Une deuxième passe de Claude vérifie chaque fait ; les questions douteuses sont rejetées.
  3. Les questions acceptées sont enregistrées dans banque-questions.js. Le jeu pioche ensuite dans ce fichier, sans Claude.

  Relançable à tout moment : seules les combinaisons thème/niveau qui n'ont pas encore assez de questions sont complétées.
  Les questions corrigées à la main dans banque-questions.js sont conservées.

  Lancement : double-clic sur generer-banque.bat
  Options   : -Target 40          nombre de questions voulu par thème et par niveau
              -Theme mobs,survie  limiter à certains thèmes
              -Level facile       limiter à certains niveaux
#>
param([int]$Target = 40, [string[]]$Theme, [string[]]$Level)

$ErrorActionPreference = "Stop"
$Root = $PSScriptRoot
$Utf8 = New-Object Text.UTF8Encoding $false
$BankPath = Join-Path $Root "banque-questions.js"

$ThemeText = [ordered]@{
  "survie"   = "le mode survie de Minecraft : fabrication (crafting), outils, nourriture, construction, agriculture"
  "mobs"     = "les créatures (mobs) de Minecraft : comportements, objets lâchés, apparitions"
  "redstone" = "la redstone et les enchantements de Minecraft (les potions ont leur propre thème)"
  "derives"  = "les jeux dérivés de Minecraft : Minecraft Dungeons, Minecraft Legends, Minecraft: Story Mode, Minecraft Earth"
  "minerais" = "les minerais et les grottes de Minecraft : où trouver chaque minerai (charbon, fer, cuivre, or, redstone, lapis-lazuli, diamant, émeraude, débris antiques), la pioche qu'il faut pour le miner, ce qu'il donne, les grottes et ce qu'on y trouve (géodes d'améthyste, grottes luxuriantes, stalactites, cités antiques, mobs des profondeurs)"
  "histoire" = "l'histoire de Minecraft : son créateur, le studio Mojang, les grandes mises à jour et les records"
  "potions"  = "les potions de Minecraft : l'alambic, les fioles, les ingrédients et ce qu'ils donnent, les effets et leur durée, la poudre de redstone et la poudre lumineuse, les potions jetables et persistantes, l'œil d'araignée fermenté, la sorcière, les morts-vivants face aux potions"
  "structures" = "les structures de Minecraft et les lieux où l'on trouve des coffres : villages, pyramides du désert et de la jungle, cabane de sorcière, igloos, avant-postes de pillards, manoir des bois, épaves de navire, ruines océaniques, trésors enfouis, monuments océaniques, puits de mine, donjons, forts, forteresses du Nether, vestiges de bastion, portails en ruine, cités et navires de l'End, anciennes cités, ruines de sentier, chambres des épreuves, fossiles"
}
$LevelText = [ordered]@{
  "facile" = "FACILE : notions de base connues d'un joueur débutant de 8 ans (mobs célèbres, outils, blocs courants)."
  "moyen"  = "MOYEN : recettes de fabrication, Nether et End, enchantements courants, mobs moins connus, jeux dérivés."
  "expert" = "EXPERT : mécaniques précises, valeurs chiffrées, redstone avancée, noms et dates des mises à jour, détails des jeux dérivés."
}

# Le quiz est destiné aux enfants et suit l'édition Bedrock : toute question qui parle de l'édition Java,
# de programmation, de mods, de commandes ou de serveurs est écartée, même si Claude en écrit une malgré la consigne.
$Forbidden = '\bjava\b|javascript|python|programm|\bcod(e|es|er|age)\b|\bscripts?\b|commande|\bmods?\b|education|\bserveurs?\b'

$GenSchema = '{"type":"object","properties":{"questions":{"type":"array","items":{"type":"object","properties":{"question":{"type":"string"},"choices":{"type":"array","items":{"type":"string"}},"answer":{"type":"integer"},"explanation":{"type":"string"},"tag":{"type":"string"}},"required":["question","choices","answer","explanation","tag"],"additionalProperties":false}}},"required":["questions"],"additionalProperties":false}'
$CheckSchema = '{"type":"object","properties":{"verdicts":{"type":"array","items":{"type":"object","properties":{"n":{"type":"integer"},"ok":{"type":"boolean"},"raison":{"type":"string"}},"required":["n","ok","raison"],"additionalProperties":false}}},"required":["verdicts"],"additionalProperties":false}'

$script:TotalTokens = 0
$script:TotalCost = 0.0

# ---------- Claude CLI ----------
function Get-ClaudeCli {
  $c = Get-Command claude -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  $local = Join-Path $env:USERPROFILE ".local\bin\claude.exe"
  if (Test-Path $local) { return $local }
  return $null
}

function Invoke-ClaudeJson($prompt, $schema, $effort, [int]$timeoutSec) {
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $script:Exe
  $psi.Arguments = "-p --output-format json --tools `"`" --json-schema `"$($schema.Replace('"', '\"'))`" --model opus --effort $effort " +
                   "--no-session-persistence --safe-mode --strict-mcp-config --disable-slash-commands --permission-prompts none"
  $psi.WorkingDirectory = $Root
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
  $psi.StandardErrorEncoding = [Text.Encoding]::UTF8

  $p = [Diagnostics.Process]::Start($psi)
  $bytes = $Utf8.GetBytes($prompt)
  $p.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
  $p.StandardInput.Close()
  $errTask = $p.StandardError.ReadToEndAsync()
  $outTask = $p.StandardOutput.ReadToEndAsync()
  if (-not $p.WaitForExit($timeoutSec * 1000)) {
    try { $p.Kill() } catch { }
    throw "Claude a mis plus de $timeoutSec s à répondre."
  }
  try { $data = $outTask.Result | ConvertFrom-Json } catch { $data = $null }
  if (-not $data -or $data.is_error -or -not $data.structured_output) {
    throw "Claude CLI (code $($p.ExitCode)) : $($errTask.Result) $($outTask.Result)"
  }
  $u = $data.usage
  $tok = [int64]$u.input_tokens + [int64]$u.cache_creation_input_tokens + [int64]$u.cache_read_input_tokens + [int64]$u.output_tokens
  $script:TotalTokens += $tok
  $script:TotalCost += [double]$data.total_cost_usd
  Write-Host ("      {0:N0} s, {1:N0} tokens, {2:N2} $" -f ($data.duration_ms / 1000), $tok, $data.total_cost_usd) -ForegroundColor DarkGray
  return $data.structured_output
}

# ---------- Prompts ----------
function New-GenPrompt($count, $themeKey, $levelKey, $avoid) {
  $avoidText = ""
  if ($avoid.Count -gt 0) {
    $avoidText = "`nCes questions existent déjà : n'écris PAS les mêmes, ni des variantes très proches :`n- " + ($avoid -join "`n- ")
  }
  $seed = Get-Random -Maximum 100000
  return @"
Écris $count questions de quiz en français sur $($ThemeText[$themeKey]).
Niveau : $($LevelText[$levelKey])

Ce quiz est destiné à des enfants.

Règles :
- Uniquement des faits exacts et vérifiables. En cas du moindre doute sur un fait, choisis une autre question.
- Utilise les noms français du jeu (ex. : Creeper, Enderman, établi, pioche, Dragon de l'Ender, Nether).
- Toutes les questions et réponses suivent l'édition Bedrock (celle des consoles, tablettes et téléphones).
  Si un fait est différent dans l'édition Java, donne la valeur de l'édition Bedrock.
  Ne parle JAMAIS de l'édition Java.
- Ne parle jamais de programmation, de code, de commandes, de blocs de commande, de mods, de scripts ou de serveurs.
- Le jeu change à chaque mise à jour : préfère les faits stables.
- Exactement 4 choix par question, tous plausibles, une seule bonne réponse sans ambiguïté.
- "answer" est l'index (0 à 3) de la bonne réponse dans "choices".
- "explanation" : une phrase courte et intéressante qui confirme la bonne réponse.
- "tag" : une étiquette courte qui situe la question (ex. : « Survie », « Mobs », « Redstone », « Minecraft Dungeons »).
- Varie les sujets à l'intérieur du thème demandé : toutes les questions doivent être différentes.
- Questions courtes (moins de 140 caractères), choix courts (moins de 50 caractères).
Variante n°$seed.$avoidText
"@
}

function New-CheckPrompt($themeKey, $items) {
  $sb = New-Object Text.StringBuilder
  for ($i = 0; $i -lt $items.Count; $i++) {
    $q = $items[$i]
    [void]$sb.AppendLine("$($i + 1). $($q.question)")
    [void]$sb.AppendLine("   A) $($q.choices[0])   B) $($q.choices[1])   C) $($q.choices[2])   D) $($q.choices[3])")
    [void]$sb.AppendLine("   Bonne réponse indiquée : $("ABCD"[$q.answer])) $($q.choices[$q.answer])")
    [void]$sb.AppendLine("   Explication : $($q.explanation)")
  }
  return @"
Tu vérifies les questions d'un quiz Minecraft destiné à des enfants. Le quiz suit l'édition Bedrock actuelle du jeu.
Thème attendu : $($ThemeText[$themeKey])

Pour chaque question numérotée, mets ok = true seulement si TOUT est vrai :
- le fait est exact dans l'édition Bedrock actuelle de Minecraft (ou dans le jeu dérivé concerné) ;
- la bonne réponse indiquée est correcte, et aucun des trois autres choix n'est correct lui aussi ;
- l'explication est exacte ;
- la question ne parle pas de l'édition Java, de programmation, de commandes, de mods ou de serveurs, et convient à des enfants ;
- la question correspond au thème attendu.
Sois strict : au moindre doute, ok = false. "raison" : quelques mots qui expliquent ton verdict.
Donne un verdict pour chaque numéro, de 1 à $($items.Count).

$($sb.ToString())
"@
}

# ---------- Banque ----------
function Get-TextKey($s) {
  $t = "$s".ToLowerInvariant().Normalize([Text.NormalizationForm]::FormD)
  $t = [regex]::Replace($t, '\p{Mn}', '')
  return [regex]::Replace($t, '[^a-z0-9]', '')
}

function Read-Bank {
  $list = New-Object System.Collections.ArrayList
  if (-not (Test-Path $BankPath)) { return ,$list }
  $text = [IO.File]::ReadAllText($BankPath, $Utf8)
  $mark = $text.IndexOf("QUIZ_BANK = ")
  $start = $(if ($mark -ge 0) { $text.IndexOf("[", $mark) } else { -1 })
  $end = $text.LastIndexOf("]")
  if ($start -lt 0 -or $end -lt $start) { throw "banque-questions.js est illisible : la ligne « window.QUIZ_BANK = [ » est introuvable." }
  try { $arr = ConvertFrom-Json $text.Substring($start, $end - $start + 1) }
  catch { throw "banque-questions.js contient une erreur (virgule ou guillemet en trop ou manquant ?) : $($_.Exception.Message)" }
  foreach ($q in $arr) { [void]$list.Add($q) }
  return ,$list
}

function Write-Bank($list) {
  $levelOrder = @{ "facile" = 0; "moyen" = 1; "expert" = 2 }
  $themeOrder = @{}; $i = 0; foreach ($k in $ThemeText.Keys) { $themeOrder[$k] = $i++ }
  $sorted = $list | Sort-Object { $themeOrder["$($_.theme)"] }, { $levelOrder["$($_.level)"] }, { "$($_.id)" }
  $lines = foreach ($q in $sorted) {
    $o = [ordered]@{ id = "$($q.id)"; theme = "$($q.theme)"; level = "$($q.level)"; tag = "$($q.tag)"; question = "$($q.question)"
                     choices = @($q.choices | ForEach-Object { "$_" }); answer = [int]$q.answer; explanation = "$($q.explanation)" }
    $json = ConvertTo-Json -InputObject $o -Compress -Depth 4
    # PowerShell 5.1 écrit les apostrophes et < > & en codes illisibles : on les remet en clair
    [regex]::Replace($json, '\\u00(27|3c|3e|26)', { param($m) [string][char][Convert]::ToInt32($m.Groups[1].Value, 16) })
  }
  $header = @"
// Banque de questions du Quiz des Blocs, écrite par Claude puis vérifiée par une deuxième passe de Claude.
// Créée et complétée par generer-banque.bat. Le jeu pioche ses questions dans ce fichier.
//
// Vous pouvez corriger ou supprimer une question à la main (une question par ligne) :
//   - answer = position de la bonne réponse dans choices : 0 pour la 1re, 1 pour la 2e, 2 pour la 3e, 3 pour la 4e ;
//   - gardez exactement 4 choix, et une virgule entre deux questions (mais pas après la dernière).
// Thèmes : survie, mobs, redstone, derives, minerais, histoire, potions, structures. Niveaux : facile, moyen, expert.

"@
  $content = $header + "window.QUIZ_BANK = [`n  " + ($lines -join ",`n  ") + "`n];`n"
  $tmp = "$BankPath.tmp"
  [IO.File]::WriteAllText($tmp, $content, $Utf8)
  Move-Item -Force $tmp $BankPath
}

function Test-Question($q) {
  $choices = @($q.choices | ForEach-Object { "$_".Trim() })
  $ans = [int]$q.answer
  if ($choices.Count -ne 4 -or $ans -lt 0 -or $ans -gt 3 -or -not "$($q.question)".Trim()) { return $null }
  if (($choices | ForEach-Object { Get-TextKey $_ } | Select-Object -Unique).Count -ne 4) { return $null }
  if ((@($q.question, $q.explanation, $q.tag) + $choices) -join " " -match $Forbidden) { return $null }
  return [pscustomobject]@{ question = "$($q.question)".Trim(); choices = $choices; answer = $ans
                            explanation = "$($q.explanation)".Trim(); tag = "$($q.tag)".Trim() }
}

# ---------- Programme principal ----------
$script:Exe = Get-ClaudeCli
if (-not $script:Exe) { Write-Host "Claude CLI est introuvable sur ce PC." -ForegroundColor Red; exit 1 }

$Theme = @($Theme | ForEach-Object { "$_" -split "," } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$Level = @($Level | ForEach-Object { "$_" -split "," } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$themes = @($ThemeText.Keys | Where-Object { $Theme.Count -eq 0 -or $Theme -contains $_ })
$levels = @($LevelText.Keys | Where-Object { $Level.Count -eq 0 -or $Level -contains $_ })
if ($themes.Count -eq 0 -or $levels.Count -eq 0) { Write-Host "Thème ou niveau inconnu." -ForegroundColor Red; exit 1 }

$bank = Read-Bank
Write-Host ""
Write-Host "  Banque actuelle : $($bank.Count) questions. Objectif : $Target par thème et par niveau." -ForegroundColor Green
Write-Host ""
$summary = New-Object System.Collections.ArrayList

foreach ($t in $themes) {
  foreach ($l in $levels) {
    $have = @($bank | Where-Object { $_.theme -eq $t -and $_.level -eq $l }).Count
    $round = 0
    while ($have -lt $Target -and $round -lt 4) {
      $round++
      $need = $Target - $have
      $ask = [Math]::Min(50, $need + [Math]::Max(3, [int][Math]::Ceiling($need * 0.3)))
      Write-Host ("[{0:HH:mm:ss}] {1} / {2} : {3} sur {4}, demande de {5} questions" -f (Get-Date), $t, $l, $have, $Target, $ask) -ForegroundColor Cyan

      # 1. Écriture
      $avoid = @($bank | Where-Object { $_.theme -eq $t } | ForEach-Object { "$($_.question)" } | Select-Object -Last 120)
      $effort = $(if ($l -eq "expert") { "medium" } else { "low" })
      try { $gen = Invoke-ClaudeJson (New-GenPrompt $ask $t $l $avoid) $GenSchema $effort (120 + 8 * $ask) }
      catch { Write-Host "    Écriture impossible : $($_.Exception.Message)" -ForegroundColor Yellow; continue }

      $keys = @{}; foreach ($q in $bank) { $keys[(Get-TextKey $q.question)] = $true }
      $candidates = New-Object System.Collections.ArrayList
      foreach ($raw in @($gen.questions)) {
        $q = Test-Question $raw
        if (-not $q) { continue }
        $k = Get-TextKey $q.question
        if ($keys.ContainsKey($k)) { continue }
        $keys[$k] = $true
        [void]$candidates.Add($q)
      }
      Write-Host "    $($candidates.Count) questions écrites et nouvelles, vérification…"
      if ($candidates.Count -eq 0) { continue }

      # 2. Vérification
      try { $check = Invoke-ClaudeJson (New-CheckPrompt $t $candidates) $CheckSchema "medium" (120 + 6 * $candidates.Count) }
      catch { Write-Host "    Vérification impossible : $($_.Exception.Message)" -ForegroundColor Yellow; continue }
      $okSet = @{}
      foreach ($v in @($check.verdicts)) {
        $n = [int]$v.n
        if ($n -lt 1 -or $n -gt $candidates.Count) { continue }
        if ($v.ok) { $okSet[$n] = $true }
        else { Write-Host "    rejetée : $($candidates[$n - 1].question)  ->  $($v.raison)" -ForegroundColor DarkYellow }
      }

      # 3. Enregistrement
      $prefix = "$t-$l-"
      $next = 1
      foreach ($b in $bank) {
        if ("$($b.id)".StartsWith($prefix) -and "$($b.id)" -match '(\d+)$' -and [int]$Matches[1] -ge $next) { $next = [int]$Matches[1] + 1 }
      }
      $added = 0
      for ($i = 0; $i -lt $candidates.Count -and $added -lt $need; $i++) {
        if (-not $okSet.ContainsKey($i + 1)) { continue }
        $q = $candidates[$i]
        [void]$bank.Add([pscustomobject]@{ id = ("{0}{1:D3}" -f $prefix, $next); theme = $t; level = $l; tag = $q.tag
                                           question = $q.question; choices = $q.choices; answer = $q.answer; explanation = $q.explanation })
        $next++; $added++
      }
      Write-Bank $bank
      $have += $added
      Write-Host "    $added questions acceptées et enregistrées ($have sur $Target)." -ForegroundColor Green
    }
    [void]$summary.Add(("  {0,-9} {1,-7} {2,3} / {3}{4}" -f $t, $l, $have, $Target, $(if ($have -lt $Target) { "   (incomplet : relancez generer-banque.bat)" } else { "" })))
  }
}

Write-Host ""
Write-Host "  Terminé. Banque : $($bank.Count) questions dans banque-questions.js" -ForegroundColor Green
$summary | ForEach-Object { Write-Host $_ }
Write-Host ("  Cette génération : {0:N0} tokens, {1:N2} $" -f $script:TotalTokens, $script:TotalCost) -ForegroundColor DarkGray
Write-Host ""
