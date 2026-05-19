import crypto from 'crypto';
import fs from 'fs';
import path from 'path';

const SCENARIOS = new Set(['direct-image', 'ui', 'background', 'character']);

function normalizeText(value) {
  return String(value ?? '')
    .replace(/\u00a0/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

function parseArgs(argv) {
  const options = {
    text: '',
    scenario: 'auto',
    all: false,
    out: path.resolve('.auto-image-workflow-data', 'queues', 'image-manifest.json'),
    idPrefix: '',
    cutout: 'auto',
    print: false,
  };

  const positional = [];
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    const next = argv[index + 1];
    switch (arg) {
      case '--text':
      case '-t':
        options.text = next;
        index += 1;
        break;
      case '--scenario':
      case '-s':
        options.scenario = normalizeScenario(next);
        index += 1;
        break;
      case '--all':
        options.all = true;
        break;
      case '--out':
      case '-o':
        options.out = path.resolve(next);
        index += 1;
        break;
      case '--id-prefix':
        options.idPrefix = normalizeText(next);
        index += 1;
        break;
      case '--cutout':
        options.cutout = normalizeCutoutMode(next);
        index += 1;
        break;
      case '--print':
        options.print = true;
        break;
      case '--help':
      case '-h':
        printHelp();
        process.exit(0);
        break;
      default:
        positional.push(arg);
        break;
    }
  }

  if (!options.text) {
    options.text = normalizeText(positional.join(' '));
  }
  if (!options.text) {
    throw new Error('Missing task text. Pass --text "生成..." or provide text as positional arguments.');
  }
  if (options.scenario !== 'auto' && !SCENARIOS.has(options.scenario)) {
    throw new Error(`Unsupported scenario: ${options.scenario}`);
  }
  if (!['auto', 'always', 'never'].includes(options.cutout)) {
    throw new Error(`Unsupported cutout mode: ${options.cutout}`);
  }

  return options;
}

function normalizeScenario(value) {
  const normalized = normalizeText(value).toLowerCase();
  const aliases = {
    image: 'direct-image',
    direct: 'direct-image',
    'direct-image': 'direct-image',
    picture: 'direct-image',
    ui: 'ui',
    interface: 'ui',
    background: 'background',
    scene: 'background',
    character: 'character',
    person: 'character',
    role: 'character',
    auto: 'auto',
    '直接生图': 'direct-image',
    图片: 'direct-image',
    生图: 'direct-image',
    界面: 'ui',
    背景: 'background',
    场景: 'background',
    人物: 'character',
    角色: 'character',
    头像: 'character',
    立绘: 'character',
  };
  return aliases[normalized] ?? normalized;
}

function normalizeCutoutMode(value) {
  const normalized = normalizeText(value).toLowerCase();
  const aliases = {
    auto: 'auto',
    yes: 'always',
    true: 'always',
    always: 'always',
    no: 'never',
    false: 'never',
    never: 'never',
    自动: 'auto',
    是: 'always',
    否: 'never',
  };
  return aliases[normalized] ?? normalized;
}

function inferScenario(text) {
  if (/(ui|界面|按钮|面板|弹窗|图标|icon|hud|横幅|banner|标签|控件|组件|卡片|边框|装饰框)/i.test(text)) {
    return 'ui';
  }
  if (/(人物|角色|头像|立绘|npc|人设|主角|配角|英雄|怪物|宠物|mascot|character|person|avatar)/i.test(text)) {
    return 'character';
  }
  if (/(背景|场景|环境|地图|关卡背景|房间背景|室内背景|室外背景|风景背景|landscape|background|scene|environment)/i.test(text)) {
    return 'background';
  }
  if (/(直接生图|生成图片|生成.+图片|概念图|插画|海报|concept art|illustration)/i.test(text)) {
    return 'direct-image';
  }
  return 'direct-image';
}

function shouldCutout(scenario, text, mode) {
  if (mode === 'always') return true;
  if (mode === 'never') return false;
  if (scenario === 'ui' || scenario === 'character') return true;
  return /(抠图|透明|去背|切图|组件|图标|按钮|头像|立绘|角色|人物)/i.test(text);
}

function makeId(scenario, text, idPrefix) {
  const hash = crypto.createHash('sha1').update(`${scenario}\n${text}`).digest('hex').slice(0, 8);
  const prefix = idPrefix || scenario;
  return `${prefix}-${hash}`;
}

function buildEntry(scenario, text, options) {
  const id = makeId(scenario, text, options.idPrefix);
  const cutoutPolicy = shouldCutout(scenario, text, options.cutout) ? 'solid_background_high_contrast' : '';
  const commonNegative = '不要文字、不要标签、不要水印、不要敏感词或违规内容';
  const singleObjectRule =
    '单主体要求：必须只生成一个独立主体/一个物品，主体单独居中且边缘完整；不要多个物品、道具套装、组合展示、物品堆叠、拼贴图、多个主体变体或多格排版，避免元素融合。';
  const entry = {
    id,
    scenario,
    prompt: '',
    styleHints: [],
    sizeRequirement: '',
  };

  if (scenario === 'ui') {
    entry.prompt = `UI：围绕“${text}”只生成一个具体游戏 UI 资产，以用户请求中的核心对象为准，例如一个按钮、一个图标、一个面板或一个横幅；${singleObjectRule} ${commonNegative}。`;
    entry.styleHints = ['统一 UI 材质', '清晰外轮廓', '单一 UI 主体'];
    entry.backgroundHints = ['纯净统一背景'];
    entry.sizeRequirement = '单个 UI 主体居中，不要生成 UI 套装或多个变体，不要真实文字，留出透明抠图和组件裁切边距。';
    entry.outputWidth = 1024;
    entry.outputHeight = 1024;
  } else if (scenario === 'background') {
    entry.prompt = `背景：围绕“${text}”生成一张单一完整游戏场景背景，无人物，空间层次清晰，适合放置角色和 UI；只保留一个主场景，不要多个场景拼接、道具堆叠或前景物品集合；${commonNegative}。`;
    entry.styleHints = ['项目世界观一致', '前中后景明确', '可用作关卡或页面背景'];
    entry.backgroundHints = ['场景纵深', '可叠加 UI 的留白区域'];
    entry.sizeRequirement = '横版或项目指定比例，关键场景不要贴边，中央和上方保留可叠加空间，避免前景堆很多小物件。';
    entry.outputWidth = 1600;
    entry.outputHeight = 900;
  } else if (scenario === 'character') {
    entry.prompt = `人物：围绕“${text}”只生成一个单独角色、人物、头像或立绘主体，全身或半身完整，边缘清楚，姿态稳定；${singleObjectRule} 不要其他人物、宠物、坐骑、随从、多个姿势或场景；${commonNegative}。`;
    entry.styleHints = ['项目角色画风', '单一角色主体', '适合透明背景交付'];
    entry.backgroundHints = ['纯净统一背景'];
    entry.sizeRequirement = '单个角色居中，四周保留安全边距，避免裁掉头发、手、脚、单件随身道具或衣摆。';
    entry.outputWidth = 1024;
    entry.outputHeight = 1024;
    entry.subjectWidthRatio = 0.78;
    entry.subjectHeightRatio = 0.86;
  } else {
    entry.prompt = `直接生图：围绕“${text}”只生成一个独立游戏物品/单体资产，以用户请求中的核心物件为唯一主体，画面干净；${singleObjectRule} 不要场景插画、展示台、多个道具或道具集合；${commonNegative}。`;
    entry.styleHints = ['项目既有美术风格', '清晰单主体', '可直接验收的单张成图'];
    entry.sizeRequirement = '单个主体居中，关键外轮廓不要贴边，便于后续裁切或缩放。';
  }

  if (cutoutPolicy) {
    entry.cutoutPolicy = cutoutPolicy;
  }
  return entry;
}

function buildManifest(options) {
  const scenarios = options.all ? [...SCENARIOS] : [options.scenario === 'auto' ? inferScenario(options.text) : options.scenario];
  return scenarios.map(scenario => buildEntry(scenario, options.text, options));
}

function writeManifest(outPath, manifest) {
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  fs.writeFileSync(outPath, `${JSON.stringify(manifest, null, 2)}\n`, 'utf8');
}

function printHelp() {
  console.log(`
Usage:
  node create-scenario-manifest.mjs --text "生成赛博按钮 UI"
  node create-scenario-manifest.mjs --text "生成冰雪女法师人物" --scenario auto
  node create-scenario-manifest.mjs --text "赛博城市场景" --all

Options:
  --text, -t <text>          Natural-language generation request
  --scenario, -s <scenario>  auto | direct-image | ui | background | character
  --all                     Generate all four scenario entries from the same text
  --out, -o <file>           Output manifest path
  --id-prefix <prefix>       Override id prefix
  --cutout <mode>            auto | always | never
  --print                   Print manifest JSON to stdout
`);
}

const options = parseArgs(process.argv.slice(2));
const manifest = buildManifest(options);
writeManifest(options.out, manifest);
if (options.print) {
  console.log(JSON.stringify(manifest, null, 2));
}
console.error(`[scenario] wrote ${manifest.length} item(s) to ${options.out}`);
