// Workbooks made on the spot: as many sheets, rows and tables as a test asks for.
import { crc32, deflateRawSync } from 'node:zlib';

function zip(parts) {
  const [body, central] = [[], []];
  let offset = 0;
  for (const [name, content] of Object.entries(parts)) {
    const [title, data] = [Buffer.from(name), Buffer.from(content)];
    const packed = deflateRawSync(data);
    const fields = Buffer.alloc(26);
    [[20, 0, 2], [8, 4, 2], [crc32(data), 10, 4], [packed.length, 14, 4], [data.length, 18, 4], [title.length, 22, 2]]
      .forEach(([value, at, size]) => fields.writeUIntLE(value, at, size));
    const rest = Buffer.alloc(14);
    rest.writeUInt32LE(offset, 10);
    body.push(Buffer.from('PK\x03\x04'), fields, title, packed);
    central.push(Buffer.from('PK\x01\x02\x14\x00'), fields, rest, title);
    offset += 30 + title.length + packed.length;
  }
  const directory = Buffer.concat(central);
  const end = Buffer.alloc(22);
  end.write('PK\x05\x06', 'latin1');
  [[central.length / 4, 8, 2], [central.length / 4, 10, 2], [directory.length, 12, 4], [offset, 16, 4]]
    .forEach(([value, at, size]) => end.writeUIntLE(value, at, size));
  return new Uint8Array(Buffer.concat([...body, directory, end]));
}

const main = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
const links = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const relationships = (list) => `<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${list.map(([id, kind, target]) => `<Relationship Id="${id}" Type="${links}/${kind}" Target="${target}"/>`).join('')}</Relationships>`;
const PIXEL = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64');

const table = (id, first) => `<table xmlns="${main}" id="${id}" name="T${id}" displayName="T${id}" ref="D${first}:E${first + 1}" totalsRowShown="0"><autoFilter ref="D${first}:E${first + 1}"/><tableColumns count="2"><tableColumn id="1" name="Name"/><tableColumn id="2" name="Price"/></tableColumns></table>`;
const underTable = (first) => `<row r="${first}"><c r="D${first}" t="s"><v>0</v></c><c r="E${first}" t="s"><v>1</v></c></row><row r="${first + 1}"><c r="D${first + 1}" t="s"><v>2</v></c><c r="E${first + 1}"><v>1</v></c></row>`;
const notes = `<comments xmlns="${main}"><authors><author>A</author></authors><commentList><comment ref="A1" authorId="0"><text><t>Note</t></text></comment></commentList></comments>`;
const shapes = '<xml xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office" xmlns:x="urn:schemas-microsoft-com:office:excel"><v:shape id="_x0000_s1025" type="#_x0000_t202"><x:ClientData ObjectType="Note"><x:Row>0</x:Row><x:Column>0</x:Column></x:ClientData></v:shape></xml>';
const drawing = `<xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="${links}"><xdr:oneCellAnchor><xdr:from><xdr:col>6</xdr:col><xdr:colOff>0</xdr:colOff><xdr:row>0</xdr:row><xdr:rowOff>0</xdr:rowOff></xdr:from><xdr:ext cx="9525" cy="9525"/><xdr:pic><xdr:nvPicPr><xdr:cNvPr id="2" name="P"/><xdr:cNvPicPr/></xdr:nvPicPr><xdr:blipFill><a:blip r:embed="p"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill><xdr:spPr/></xdr:pic><xdr:clientData/></xdr:oneCellAnchor></xdr:wsDr>`;

/**
 * Every sheet has a broken name of its own. `isFull`: shared strings, and on every sheet a table, a note, a picture and a
 * rule. `tables`: so many more on the first sheet of a full workbook.
 * @param {{sheets?: number, rows?: number, styles?: string, isFull?: boolean, tables?: number}} options
 */
export function workbook({ sheets = 1, rows = 1, styles = '', isFull = false, tables = 0 }) {
  const type = (kind) => `application/vnd.openxmlformats-officedocument.${kind}+xml`;
  const each = (make) => Array.from({ length: sheets }, (_, index) => make(index + 1)).join('');
  const lines = Array.from({ length: rows }, (_, row) => `<row r="${row + 1}"><c r="A${row + 1}"><v>${row}</v></c><c r="B${row + 1}"><f>A${row + 1}*2</f><v>${row * 2}</v></c></row>`).join('');
  const parts = {
    '[Content_Types].xml': '',
    '_rels/.rels': relationships([['rId1', 'officeDocument', 'xl/workbook.xml']]),
    'xl/workbook.xml': `<workbook xmlns="${main}" xmlns:r="${links}"><sheets>${each((n) => `<sheet name="S${n}" sheetId="${n}" r:id="rId${n}"/>`)}</sheets><definedNames>${each((n) => `<definedName name="n" localSheetId="${n - 1}">#REF!</definedName>`)}</definedNames></workbook>`,
    'xl/_rels/workbook.xml.rels': '',
    'xl/styles.xml': `<styleSheet xmlns="${main}"><fonts count="1"><font><sz val="11"/><name val="Calibri"/></font></fonts><fills count="1"><fill><patternFill patternType="none"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf/></cellStyleXfs><cellXfs count="1"><xf/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>${styles}</styleSheet>`,
  };
  const types = [['/xl/workbook.xml', 'spreadsheetml.sheet.main'], ['/xl/styles.xml', 'spreadsheetml.styles']];
  const own = [...Array.from({ length: sheets }, (_, n) => [`rId${n + 1}`, 'worksheet', `worksheets/sheet${n + 1}.xml`]), ['s', 'styles', 'styles.xml']];
  if (isFull) {
    parts['xl/sharedStrings.xml'] = `<sst xmlns="${main}">${['Name', 'Price', 'Tea'].map((word) => `<si><t>${word}</t></si>`).join('')}</sst>`;
    parts['xl/media/image1.png'] = PIXEL;
    types.push(['/xl/sharedStrings.xml', 'spreadsheetml.sharedStrings']);
    own.push(['t', 'sharedStrings', 'sharedStrings.xml']);
  }
  let count = 0;
  for (let n = 1; n <= sheets; n += 1) {
    types.push([`/xl/worksheets/sheet${n}.xml`, 'spreadsheetml.worksheet']);
    let [cells, rest] = [lines, ''];
    if (isFull) {
      const mine = Array.from({ length: n === 1 ? tables + 1 : 1 }, (_, index) => ({ id: count + index + 1, first: rows + 2 + index * 3 }));
      count += mine.length;
      for (const { id, first } of mine) {
        cells += underTable(first);
        parts[`xl/tables/table${id}.xml`] = table(id, first);
        types.push([`/xl/tables/table${id}.xml`, 'spreadsheetml.table']);
      }
      rest = `<conditionalFormatting sqref="A1:A9"><cfRule type="expression" priority="1"><formula>A1&gt;5</formula></cfRule></conditionalFormatting><drawing r:id="d"/><legacyDrawing r:id="v"/><tableParts count="${mine.length}">${mine.map(({ id }) => `<tablePart r:id="t${id}"/>`).join('')}</tableParts>`;
      parts[`xl/worksheets/_rels/sheet${n}.xml.rels`] = relationships([
        ['d', 'drawing', `../drawings/drawing${n}.xml`], ['v', 'vmlDrawing', `../drawings/notes${n}.vml`], ['c', 'comments', `../comments${n}.xml`],
        ...mine.map(({ id }) => [`t${id}`, 'table', `../tables/table${id}.xml`]),
      ]);
      parts[`xl/drawings/drawing${n}.xml`] = drawing;
      parts[`xl/drawings/_rels/drawing${n}.xml.rels`] = relationships([['p', 'image', '../media/image1.png']]);
      parts[`xl/drawings/notes${n}.vml`] = shapes;
      parts[`xl/comments${n}.xml`] = notes;
      types.push([`/xl/drawings/drawing${n}.xml`, 'drawing'], [`/xl/comments${n}.xml`, 'spreadsheetml.comments']);
    }
    parts[`xl/worksheets/sheet${n}.xml`] = `<worksheet xmlns="${main}" xmlns:r="${links}"><sheetData>${cells}</sheetData>${rest}</worksheet>`;
  }
  parts['[Content_Types].xml'] = `<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="vml" ContentType="application/vnd.openxmlformats-officedocument.vmlDrawing"/><Default Extension="png" ContentType="image/png"/>${types.map(([name, kind]) => `<Override PartName="${name}" ContentType="${type(kind)}"/>`).join('')}</Types>`;
  parts['xl/_rels/workbook.xml.rels'] = relationships(own);
  return zip(parts);
}
