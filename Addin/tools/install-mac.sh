#!/bin/bash
# Puts the manifest of a built panel (Addin/build.mjs) into the folder from which Excel for Mac
# takes add-ins under test, or takes it away. Touches no other file, no settings and no keychain,
# and does not start or stop Excel.
set -euo pipefail

usage() {
  cat <<'TEXT'
Использование / Usage:
  install-mac.sh [--panel DIR] [--dry-run] [--folder DIR]
  install-mac.sh --remove [--dry-run] [--folder DIR]

  --panel    собранная панель; без него – папка page рядом или Addin/dist
             the built panel; by default the folder "page" beside this script or Addin/dist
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
panel=""
folder=""
while [ $# -gt 0 ]; do
  case "$1" in
    --remove) remove=true ;;
    --dry-run) dry_run=true ;;
    --panel | --folder)
      [ $# -ge 2 ] && [ -n "$2" ] || wrong_usage
      if [ "$1" = --panel ]; then panel="$2"; else folder="$2"; fi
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
if $remove && [ -n "$panel" ]; then wrong_usage; fi

# The ids of tools/make-manifests.mjs: they never change.
main_id="6027a991-2c5f-496c-ae95-e3a3abed723d"
dev_id="4c6af8d2-ae76-4245-a46c-b726bcdefed9"

here="$(cd "$(dirname "$0")" && pwd)"
if [ -z "$panel" ]; then
  panel="$here/page"
  [ -d "$panel" ] || panel="$(dirname "$here")/dist"
fi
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
is_ours() { # installed file, id
  [ -f "$1" ] && [ ! -L "$1" ] && [ "$(id_of "$1")" = "$2" ]
}

if $remove; then
  found=false
  for name in manifest.xml manifest.dev.xml; do
    target="$folder/sheetslim-$name"
    id="$main_id"
    [ "$name" = manifest.xml ] || id="$dev_id"
    if [ ! -e "$target" ] && [ ! -L "$target" ]; then continue; fi
    found=true
    if ! is_ours "$target" "$id"; then
      echo "Не трогаю, это не наш файл / Left alone, not our file: $target"
    elif $dry_run; then
      echo "Будет удалён / Would be removed: $target"
    else
      rm -- "$target"
      echo "Удалён / Removed: $target"
    fi
  done
  $found || echo "Файлов SheetSlim нет / No files of SheetSlim in: $folder"
  echo "Перезапустите Excel. Кнопка осталась – очистите кэш, см. README."
  echo "Restart Excel. If the button is still there, clear the cache: see README."
  exit 0
fi

source_file="$panel/manifest.xml"
[ -f "$source_file" ] && [ -f "$panel/index.html" ] ||
  fail "нет собранной панели, сначала Addin/build.mjs / no built panel, run Addin/build.mjs first: $panel"
id="$(id_of "$source_file")"
page="$(page_of "$source_file")"
case "$id" in
  "$main_id") target="$folder/sheetslim-manifest.xml" ;;
  "$dev_id") target="$folder/sheetslim-manifest.dev.xml" ;;
  *) fail "это не описание SheetSlim / not a manifest of SheetSlim: $source_file" ;;
esac

# While there is no site, the panel comes from this computer only: our id says nothing about whose pages they are.
case "$page" in
  https://localhost/* | https://localhost:[0-9]*) ;;
  *) fail "описание ведёт не на этот компьютер / the manifest leads to another computer: $page" ;;
esac
# An address may also be spelled by numbers of its letters or stand in the head of the document: nobody writes ours so.
if grep -Eq '&#|<!(DOCTYPE|ENTITY)' "$source_file"; then
  fail "описание записано необычно, поставить нельзя / unusual writing in the manifest: $source_file"
fi
foreign="$(grep -Eio 'https?://[^"<> '"'"']*' "$source_file" |
  grep -Ev '^(https://localhost(:[0-9]+)?/.*|http://schemas\.microsoft\.com/.*|http://www\.w3\.org/.*|https://github\.com/qhv7jb7n7v-design/sheetslim)$' |
  head -n 1 || true)"
[ -z "$foreign" ] || fail "в описании чужой адрес / an address of another site in the manifest: $foreign"

if [ -e "$target" ] || [ -L "$target" ]; then
  is_ours "$target" "$id" || fail "под этим именем лежит чужой файл / not our file under this name: $target"
fi

echo "Описание / Manifest: $source_file"
echo "Id:                  $id"
echo "Панель / Panel:      $page"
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
cat "$source_file" >"$temporary"
chmod 644 "$temporary"
mv -f -- "$temporary" "$target"
echo "Готово. Перезапустите Excel: кнопка SheetSlim – на вкладке «Главная»."
echo "Done. Restart Excel: the SheetSlim button is on the Home tab."
