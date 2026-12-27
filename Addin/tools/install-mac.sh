#!/bin/bash
# Puts the manifest of the SheetSlim add-in into the folder from which Excel for Mac takes
# add-ins under test, or takes it away. Touches no other file, no settings and no keychain,
# and does not start or stop Excel.
set -euo pipefail

usage() {
  cat <<'TEXT'
Использование / Usage:
  install-mac.sh [--dev] [--url https://...] [--dry-run] [--folder DIR]
  install-mac.sh --remove [--dry-run] [--folder DIR]

  --dev      пробное описание (адрес https://localhost:3000) вместо рабочего
             the manifest for a local server instead of the published one
  --url      другой адрес панели, без косой черты в конце
             another address of the panel, no slash at the end
  --remove   убрать файлы SheetSlim, рабочий и пробный
             remove the files of SheetSlim, both manifests
  --dry-run  только показать, что будет сделано / only show what would be done
  --folder   другая папка вместо wef в Excel, для проверки скрипта
             another folder instead of Excel's wef, to test this script
TEXT
}

fail() {
  echo "install-mac.sh: $1" >&2
  exit 1
}

wrong_usage() {
  usage >&2
  exit 64
}

remove=false
dry_run=false
variant=""
url=""
folder=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dev) variant="dev" ;;
    --remove) remove=true ;;
    --dry-run) dry_run=true ;;
    --url | --folder)
      [ $# -ge 2 ] && [ -n "$2" ] || wrong_usage
      if [ "$1" = --url ]; then url="$2"; else folder="$2"; fi
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *) wrong_usage ;;
  esac
  shift
done
if $remove && [ -n "$variant$url" ]; then wrong_usage; fi

addin="$(cd "$(dirname "$0")/.." && pwd)"
container="$HOME/Library/Containers/com.microsoft.Excel/Data/Documents"
if [ -z "$folder" ]; then
  folder="$container/wef"
  if ! $remove && [ ! -d "$container" ]; then
    fail "нет папки $container: откройте Excel хотя бы один раз / open Excel once first"
  fi
elif [ ! -d "$folder" ]; then
  fail "нет папки / no such folder: $folder"
fi

first_match() { # file, sed expression with one group
  sed -n "$2" "$1" | head -n 1
}
id_of() { first_match "$1" 's|^ *<Id>\([^<]*\)</Id>.*$|\1|p'; }
page_of() { first_match "$1" 's|^ *<SourceLocation DefaultValue="\([^"]*\)"/>.*$|\1|p'; }

# A file is ours only when both its name and its id are.
is_ours() { # installed file, our manifest
  [ -f "$1" ] && [ ! -L "$1" ] && [ "$(id_of "$1")" = "$(id_of "$2")" ]
}

if $remove; then
  found=false
  for name in manifest.xml manifest.dev.xml; do
    target="$folder/sheetslim-$name"
    if [ ! -e "$target" ] && [ ! -L "$target" ]; then continue; fi
    found=true
    if ! is_ours "$target" "$addin/$name"; then
      echo "Не трогаю, это не наш файл / Left alone, not our file: $target"
    elif $dry_run; then
      echo "Будет удалён / Would be removed: $target"
    else
      rm -- "$target"
      echo "Удалён / Removed: $target"
    fi
  done
  $found || echo "Файлов SheetSlim нет / No files of SheetSlim in: $folder"
  echo "Перезапустите Excel. Кнопка осталась – очистите кэш, см. Addin/README.md."
  echo "Restart Excel. If the button is still there, clear the cache: see Addin/README.md."
  exit 0
fi

name="manifest${variant:+.$variant}.xml"
source_file="$addin/$name"
target="$folder/sheetslim-$name"
page="$(page_of "$source_file")"
site="${page%/index.html}"
[ -n "$(id_of "$source_file")" ] && [ -n "$site" ] || fail "не разобрать / cannot read $source_file"

if [ -n "$url" ]; then
  # Only characters that need no escaping, neither in XML nor in sed.
  pattern='^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~-]+)*$'
  [[ "$url" =~ $pattern ]] || fail "нужен адрес https без косой черты в конце / an https address with no slash at the end: $url"
else
  url="$site"
fi

if [ -e "$target" ] || [ -L "$target" ]; then
  is_ours "$target" "$source_file" || fail "под этим именем лежит чужой файл / not our file under this name: $target"
fi

echo "Описание / Manifest: $source_file"
echo "Id:                  $(id_of "$source_file")"
echo "Панель / Panel:      $url/index.html"
echo "Права / Permission:  $(first_match "$source_file" 's|^ *<Permissions>\([^<]*\)</Permissions>.*$|\1|p')"
echo "Куда / To:           $target"
if $dry_run; then
  echo "Ничего не записано / Nothing was written (--dry-run)"
  exit 0
fi

[ -d "$folder" ] || mkdir "$folder"
# The name starts with a dot and does not end in .xml until the file is complete.
temporary="$(mktemp "$folder/.sheetslim.XXXXXX")"
trap 'rm -f -- "$temporary"' EXIT
sed "s|\"$site/|\"$url/|g" "$source_file" >"$temporary"
chmod 644 "$temporary"
mv -f -- "$temporary" "$target"
echo "Готово. Перезапустите Excel: кнопка SheetSlim – на вкладке «Главная»."
echo "Done. Restart Excel: the SheetSlim button is on the Home tab."
