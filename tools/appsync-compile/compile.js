#!/usr/bin/env node
// Compiles the upstream TEAM Amplify (Gen 1) GraphQL schema into plain AppSync
// artifacts, without an AWS account and without the Amplify CLI:
//
//   node compile.js <path to upstream checkout> <output dir>
//
// Output:
//   schema.graphql          compiled schema, ready for aws_appsync_graphql_api
//   templates/**            VTL mapping templates with __TOKEN__ placeholders
//   manifest.json           tables, data sources, pipeline functions, resolvers
//
// Placeholders, replaced by Terraform at plan time:
//   __API_ID__ __PARTITION__ __ACCOUNT_ID__ __REGION__
//   __AUTH_ROLE_NAME__ __UNAUTH_ROLE_NAME__ __IDENTITY_POOL_ID__
//   __ADMIN_ROLES__ (a VTL list literal)
//   __TABLE_PREFIX__<table key> (a DynamoDB table name)
//
// The transformer is 2.5.3, the release Amplify Gen 2's graphql-api-construct 1.22.5 pins. The
// Amplify CLI, which upstream deploys with, still runs 1.8.7, but 1.8.7 does not compile with an
// aws-cdk-lib newer than 2.251.0, whose bundled packages carry open advisories. From upstream's schema
// the two releases generate the same pipelines apart from the differences docs/design-review.md
// lists. Three of them are handled here: upstream's slot templates share a file name with generated
// ones, shared init functions take keys that 1.8.7 used for other templates, and one filter type of
// the web app was renamed.

const fs = require('fs');
const path = require('path');
const cdk = require('aws-cdk-lib');
const graphql = require('graphql');
const { executeTransform } = require('@aws-amplify/graphql-transformer');
const core = require('@aws-amplify/graphql-transformer-core');
const ttl = require('graphql-ttl-transformer');

const TtlTransformer = ttl.default || ttl.TtlTransformer;
const ENV = 'TEAMENV';
const ADMIN_ROLE_MARK = '__ADMIN_ROLE_MARK__';

const [upstream, outDir] = process.argv.slice(2);
if (!upstream || !outDir) {
  console.error('usage: node compile.js <upstream checkout> <output dir>');
  process.exit(2);
}

// --- input ------------------------------------------------------------------

const apiDir = path.join(upstream, 'amplify/backend/api/team');
const schema = fs.readFileSync(path.join(apiDir, 'schema.graphql'), 'utf8');
const userTemplates = {};
for (const f of fs.readdirSync(path.join(apiDir, 'resolvers'))) {
  if (f.endsWith('.vtl')) userTemplates[f] = fs.readFileSync(path.join(apiDir, 'resolvers', f), 'utf8');
}

// Same grouping the Amplify CLI applies to files in api/<name>/resolvers.
const SLOT_NAMES = new Set(['init', 'preAuth', 'auth', 'postAuth', 'preDataLoad', 'preUpdate', 'preSubscribe', 'postDataLoad', 'postUpdate', 'finish']);
function parseUserDefinedSlots(templates) {
  const grouped = {};
  for (const [fileName, template] of Object.entries(templates)) {
    const parts = fileName.split('.');
    const slotName = parts[2];
    if (!SLOT_NAMES.has(slotName)) continue;
    const kind = parts[parts.length - 2] === 'res' ? 'responseResolver' : 'requestResolver';
    const resolverName = `${parts[0]}.${parts[1]}`;
    const order = `order${Number(parts[3]) || 0}`;
    const hash = `${resolverName}#${slotName}`;
    grouped[hash] = grouped[hash] || {};
    grouped[hash][order] = grouped[hash][order] || { resolverTypeName: parts[0], resolverFieldName: parts[1], slotName };
    grouped[hash][order][kind] = { fileName, template };
  }
  const res = {};
  for (const [hash, numbered] of Object.entries(grouped)) {
    const name = hash.split('#')[0];
    const ordered = Object.entries(numbered).sort(([a], [b]) => a.localeCompare(b)).map(([, v]) => v);
    res[name] = (res[name] || []).concat(ordered);
  }
  return res;
}

// --- transform --------------------------------------------------------------

const assets = {};
const app = new cdk.App();
const root = new cdk.Stack(app, 'root');
new cdk.CfnParameter(root, 'env', { type: 'String', default: 'NONE' });

executeTransform({
  scope: root,
  schema,
  nestedStackProvider: { provide: (scope, name) => new cdk.NestedStack(scope, name) },
  assetProvider: {
    provide: (scope, name, props) => {
      // The transformer gives upstream's own slot templates (api/team/resolvers/*.vtl) the file name
      // of the generated template they follow, and names a template that several resolvers share
      // after the first of them: Mutation.createRequests.init.1.req.vtl is both upstream's
      // createRequests check and the defaults every create mutation runs. Upstream's copies go under
      // upstream/, so neither can replace the other.
      const base = props.fileName.replace(/^resolvers\//, '');
      const key = props.fileName === `resolvers/${base}` && userTemplates[base] === props.fileContent ? `resolvers/upstream/${base}` : props.fileName;
      // Two different templates under one name would make one of them silently win.
      if (assets[key] !== undefined && assets[key] !== props.fileContent) {
        throw new Error(`two different templates are both named ${key}`);
      }
      assets[key] = props.fileContent;
      return { assetHash: 'x', httpUrl: `https://ASSET/${key}`, s3BucketName: 'ASSET', s3ObjectKey: key, s3ObjectUrl: `s3://ASSET/${key}` };
    },
  },
  synthParameters: {
    amplifyEnvironmentName: ENV,
    apiName: 'team',
    authenticatedUserRoleName: '__AUTH_ROLE_NAME__',
    unauthenticatedUserRoleName: '__UNAUTH_ROLE_NAME__',
    userPoolId: '__USER_POOL_ID__',
    identityPoolId: '__IDENTITY_POOL_ID__',
    adminRoles: [ADMIN_ROLE_MARK],
  },
  transformersFactoryArgs: { customTransformers: [new TtlTransformer()] },
  authConfig: {
    defaultAuthentication: { authenticationType: 'AMAZON_COGNITO_USER_POOLS', userPoolConfig: { userPoolId: '__USER_POOL_ID__' } },
    additionalAuthenticationProviders: [{ authenticationType: 'AWS_IAM' }],
  },
  userDefinedSlots: parseUserDefinedSlots(userTemplates),
  dataSourceStrategies: core.constructDataSourceStrategies(schema, core.DDB_DEFAULT_DATASOURCE_STRATEGY),
  // Values of the upstream project's amplify/cli.json feature flags; flags the
  // file does not set take the Amplify CLI default for existing projects.
  transformParameters: {
    enableTransformerCfnOutputs: true,
    shouldDeepMergeDirectiveConfigDefaults: false,
    disableResolverDeduping: false,
    sandboxModeEnabled: false,
    allowDestructiveGraphqlSchemaUpdates: false,
    replaceTableUponGsiUpdate: false,
    allowGen1Patterns: true,
    useSubUsernameForDefaultIdentityClaim: true,
    populateOwnerFieldForStaticGroupAuth: false,
    suppressApiKeyGeneration: false,
    subscriptionsInheritPrimaryAuth: false,
    secondaryKeyAsGSI: true,
    enableAutoIndexQueryNames: false,
    respectPrimaryKeyAttributesOnConnectionField: false,
    enableSearchNodeToNodeEncryption: false,
    enableGen2Migration: false,
  },
});

const assembly = app.synth();

// The CLI lets a file in resolvers/ replace a generated template of the same name.
for (const [name, content] of Object.entries(userTemplates)) {
  const key = `resolvers/${name}`;
  if (assets[key] !== undefined && !SLOT_NAMES.has(name.split('.')[2])) assets[key] = content;
}

// --- read the synthesized stacks -------------------------------------------

const stacks = {};
for (const f of fs.readdirSync(assembly.directory)) {
  if (f.endsWith('.template.json')) stacks[f] = JSON.parse(fs.readFileSync(path.join(assembly.directory, f), 'utf8'));
}
const rootFile = 'root.template.json';
const rootTpl = stacks[rootFile];

// nested stack logical id in root -> template file
const nestedFile = {};
for (const [id, res] of Object.entries(rootTpl.Resources)) {
  if (res.Type !== 'AWS::CloudFormation::Stack') continue;
  const base = id.split('NestedStack')[0];
  const file = Object.keys(stacks).find((f) => f.startsWith(`root${base}`) && f.endsWith('.nested.template.json') && /^[0-9A-F]{8}$/.test(f.slice(`root${base}`.length, -'.nested.template.json'.length)));
  if (!file) throw new Error(`no template for nested stack ${id}`);
  nestedFile[id] = file;
}
const fileNested = Object.fromEntries(Object.entries(nestedFile).map(([k, v]) => [v, k]));

const fail = (msg, v) => { throw new Error(`${msg}: ${JSON.stringify(v).slice(0, 300)}`); };

// Resolve a value to { ref: [file, logicalId, attr] } or a string.
function resolve(v, file) {
  if (typeof v === 'string') return v;
  if (typeof v === 'number' || typeof v === 'boolean') return String(v);
  if (v === null || typeof v !== 'object' || Array.isArray(v)) fail('cannot resolve', v);
  const tpl = stacks[file];
  if ('Ref' in v) {
    const r = v.Ref;
    if (r === 'AWS::Partition') return '__PARTITION__';
    if (r === 'AWS::AccountId') return '__ACCOUNT_ID__';
    if (r === 'AWS::Region') return '__REGION__';
    if (r === 'env') return ENV;
    if (tpl.Resources[r]) return { ref: [file, r, 'Ref'] };
    if (tpl.Parameters && tpl.Parameters[r]) {
      if (file === rootFile) fail('unresolved root parameter', v);
      const passed = rootTpl.Resources[fileNested[file]].Properties.Parameters[r];
      if (passed === undefined) fail('parameter not passed by root', v);
      return resolve(passed, rootFile);
    }
    fail('unknown Ref', v);
  }
  if ('Fn::GetAtt' in v) {
    const [id, attr] = v['Fn::GetAtt'];
    if (tpl.Resources[id] && tpl.Resources[id].Type === 'AWS::CloudFormation::Stack') {
      const target = nestedFile[id];
      const out = stacks[target].Outputs[attr.replace(/^Outputs\./, '')];
      if (!out) fail('unknown nested output', v);
      return resolve(out.Value, target);
    }
    return { ref: [file, id, attr] };
  }
  if ('Fn::Join' in v) {
    const [sep, parts] = v['Fn::Join'];
    return parts.map((p) => asString(resolve(p, file), p)).join(sep);
  }
  if ('Fn::Sub' in v) {
    const arg = v['Fn::Sub'];
    const [str, vars] = Array.isArray(arg) ? arg : [arg, {}];
    return str.replace(/\$\{([^}]+)\}/g, (_, name) => asString(name in vars ? resolve(vars[name], file) : resolve({ Ref: name }, file), name));
  }
  if ('Fn::If' in v) {
    const [cond, yes, no] = v['Fn::If'];
    if (cond === 'HasEnvironmentParameter') return resolve(yes, file);
    fail('unsupported condition', v);
  }
  fail('unsupported intrinsic', v);
}
function asString(r, src) {
  if (typeof r === 'string') return r;
  const [file, id, attr] = r.ref;
  const type = stacks[file].Resources[id].Type;
  if (type === 'AWS::AppSync::GraphQLApi' && attr === 'ApiId') return '__API_ID__';
  if (type === 'AWS::DynamoDB::Table' && attr === 'Ref') return `__TABLE_PREFIX__${tableKey[`${file}/${id}`]}`;
  fail('reference cannot be rendered as text', src);
}
const refOf = (v, file) => {
  const r = resolve(v, file);
  if (typeof r === 'string') fail('expected a resource reference', v);
  return r.ref;
};

// --- build the manifest -----------------------------------------------------

const templates = {}; // relative path -> content
const adminRolesLiteral = new RegExp(`\\[\\s*"${ADMIN_ROLE_MARK}"\\s*\\]`, 'g');
// The first of three deliberate changes to what the transformer generates (the others: the names of
// shared init functions and the ModelrequestsFilterInput copy, both below). Its Lambda invoke template passes the
// whole HTTP request to the function, headers included, so the caller's token reaches every function
// behind the API, and two of upstream's functions print their event to CloudWatch Logs. No function
// reads event.request, so the line is dropped.
const requestLine = /^\s*"request": \$util\.toJson\(\$ctx\.request\),\n/m;
let requestLinesDropped = 0;
function finish(text) {
  let out = text.replace(adminRolesLiteral, '__ADMIN_ROLES__');
  if (/"operation": "Invoke"/.test(out)) {
    if (!requestLine.test(out)) throw new Error(`Lambda invoke template without the expected request line: ${out.slice(0, 200)}`);
    out = out.replace(requestLine, '');
    requestLinesDropped += 1;
  }
  if (out.includes('$ctx.request') || out.includes('$context.request')) {
    throw new Error(`template still passes the HTTP request on: ${out.slice(0, 200)}`);
  }
  for (const leftover of [ADMIN_ROLE_MARK, ENV, '__USER_POOL_ID__', 'ASSET']) {
    if (out.includes(leftover)) throw new Error(`template still contains ${leftover}: ${out.slice(0, 200)}`);
  }
  return out;
}
function template(props, kind, file, inlineName) {
  const s3 = props[`${kind}MappingTemplateS3Location`];
  const inline = props[`${kind}MappingTemplate`];
  let rel;
  let content;
  if (s3 !== undefined) {
    const key = asString(resolve(s3, file), s3).replace(/^s3:\/\/ASSET\//, '');
    if (assets[key] === undefined) throw new Error(`missing asset ${key}`);
    rel = key.replace(/^resolvers\//, '');
    content = assets[key];
  } else if (inline !== undefined) {
    rel = `inline/${inlineName}.${kind === 'Request' ? 'req' : 'res'}.vtl`;
    content = asString(resolve(inline, file), inline);
  } else {
    return null;
  }
  content = finish(content);
  if (templates[rel] !== undefined && templates[rel] !== content) throw new Error(`template name collision: ${rel}`);
  templates[rel] = content;
  return rel;
}

const manifest = { tables: {}, data_sources: {}, functions: {}, resolvers: {} };
const tableKey = {}; // "file/logicalId" -> table key
const dsKey = {};
const fnKey = {};

for (const [file, tpl] of Object.entries(stacks)) {
  for (const [id, res] of Object.entries(tpl.Resources)) {
    if (res.Type !== 'AWS::DynamoDB::Table') continue;
    const p = res.Properties;
    const name = asString(resolve(p.TableName, file), p.TableName).replace(new RegExp(`-__API_ID__-${ENV}$`), '');
    const keyOf = (schema, type) => (schema.find((k) => k.KeyType === type) || {}).AttributeName || null;
    manifest.tables[name] = {
      hash_key: keyOf(p.KeySchema, 'HASH'),
      range_key: keyOf(p.KeySchema, 'RANGE'),
      attributes: p.AttributeDefinitions.map((a) => ({ name: a.AttributeName, type: a.AttributeType })),
      global_secondary_indexes: (p.GlobalSecondaryIndexes || []).map((g) => ({
        name: g.IndexName,
        hash_key: keyOf(g.KeySchema, 'HASH'),
        range_key: keyOf(g.KeySchema, 'RANGE'),
        projection_type: g.Projection.ProjectionType,
      })),
      ttl_attribute: p.TimeToLiveSpecification && p.TimeToLiveSpecification.Enabled ? p.TimeToLiveSpecification.AttributeName : null,
      stream_view_type: p.StreamSpecification ? p.StreamSpecification.StreamViewType : null,
    };
    tableKey[`${file}/${id}`] = name;
  }
}

for (const [file, tpl] of Object.entries(stacks)) {
  for (const [id, res] of Object.entries(tpl.Resources)) {
    if (res.Type !== 'AWS::AppSync::DataSource') continue;
    const p = res.Properties;
    const entry = { type: p.Type };
    if (p.Type === 'AMAZON_DYNAMODB') {
      const [f, t] = refOf(p.DynamoDBConfig.TableName, file);
      entry.table = tableKey[`${f}/${t}`];
    } else if (p.Type === 'AWS_LAMBDA') {
      const arn = asString(resolve(p.LambdaConfig.LambdaFunctionArn, file), p.LambdaConfig);
      const m = arn.match(new RegExp(`:function:([A-Za-z0-9]+)-${ENV}$`));
      if (!m) throw new Error(`unexpected lambda arn ${arn}`);
      entry.function = m[1];
    } else if (p.Type !== 'NONE') {
      throw new Error(`unsupported data source type ${p.Type}`);
    }
    if (manifest.data_sources[p.Name]) throw new Error(`duplicate data source ${p.Name}`);
    manifest.data_sources[p.Name] = entry;
    dsKey[`${file}/${id}`] = p.Name;
  }
}

for (const [file, tpl] of Object.entries(stacks)) {
  for (const [id, res] of Object.entries(tpl.Resources)) {
    if (res.Type !== 'AWS::AppSync::FunctionConfiguration') continue;
    const p = res.Properties;
    if (manifest.functions[p.Name]) throw new Error(`duplicate function name ${p.Name}`);
    const ds = resolve(p.DataSourceName, file);
    manifest.functions[p.Name] = {
      data_source: dsKey[`${ds.ref[0]}/${ds.ref[1]}`],
      function_version: p.FunctionVersion,
      request_template: template(p, 'Request', file, p.Name),
      response_template: template(p, 'Response', file, p.Name),
    };
    if (!manifest.functions[p.Name].data_source) throw new Error(`no data source for ${p.Name}`);
    fnKey[`${file}/${id}`] = p.Name;
  }
}

for (const [file, tpl] of Object.entries(stacks)) {
  for (const [, res] of Object.entries(tpl.Resources)) {
    if (res.Type !== 'AWS::AppSync::Resolver') continue;
    const p = res.Properties;
    if (p.Kind !== 'PIPELINE') throw new Error(`unsupported resolver kind ${p.Kind}`);
    const key = `${p.TypeName}.${p.FieldName}`;
    manifest.resolvers[key] = {
      type: p.TypeName,
      field: p.FieldName,
      functions: p.PipelineConfig.Functions.map((f) => {
        const [ff, fid] = refOf(f, file);
        const k = fnKey[`${ff}/${fid}`];
        if (!k) throw new Error(`unknown pipeline function in ${key}`);
        return k;
      }),
      request_template: template(p, 'Request', file, key),
      response_template: template(p, 'Response', file, key),
    };
  }
}

// --- function names: a key keeps its meaning across releases ------------------

// A function's name is its key in Terraform state. A key that a released version used and that comes
// to hold another template is rewritten on upgrade before its resolvers move to their new pipelines,
// which then run the wrong template for a few seconds. 2.5.3 names the shared create and update
// defaults after their first resolver, MutationcreateRequestsinit0Function and ...updateRequests...,
// the keys under which 1.8.7 ran upstream's checks. Shared init functions are named after no resolver
// instead, so the moved blocks in appsync.tf rename every function without changing its template.
const sharedBy = {};
for (const [key, r] of Object.entries(manifest.resolvers)) {
  for (const f of r.functions) (sharedBy[f] = sharedBy[f] || []).push(key);
}
const renamed = {};
for (const [name, users] of Object.entries(sharedBy)) {
  const m = name.match(/^Mutation(create|update|delete)[A-Za-z0-9]+init(\d+)Function$/);
  if (!m || users.length < 2) continue;
  const to = `Mutation${m[1]}Sharedinit${m[2]}Function`;
  if (manifest.functions[to] || Object.values(renamed).includes(to)) throw new Error(`cannot rename ${name}: ${to} exists`);
  renamed[name] = to;
}
const EXPECTED_RENAMES = ['MutationcreateRequestsinit0Function', 'MutationupdateRequestsinit0Function'];
if (Object.keys(renamed).sort().join() !== EXPECTED_RENAMES.join()) {
  throw new Error(`shared init functions changed (${Object.keys(renamed).join(', ')}); check the moved blocks in appsync.tf`);
}
for (const [from, to] of Object.entries(renamed)) {
  const fn = manifest.functions[from];
  delete manifest.functions[from];
  for (const [kind, ext] of [['request', 'req'], ['response', 'res']]) {
    const rel = fn[`${kind}_template`];
    if (rel !== `inline/${from}.${ext}.vtl`) continue;
    fn[`${kind}_template`] = `inline/${to}.${ext}.vtl`;
    if (templates[fn[`${kind}_template`]] !== undefined) throw new Error(`template name collision: ${fn[`${kind}_template`]}`);
    templates[fn[`${kind}_template`]] = templates[rel];
    delete templates[rel];
  }
  manifest.functions[to] = fn;
  for (const r of Object.values(manifest.resolvers)) r.functions = r.functions.map((f) => (f === from ? to : f));
}

// --- schema: what upstream's web app expects ----------------------------------

// 1.8.7 named the filter argument of the index queries on the model `requests`
// ModelrequestsFilterInput, and the web app declares that name in src/graphql/queries.js. 2.5.3 names
// it ModelRequestsFilterInput, the type listRequests uses. Keep the old name: copy the type under it
// and point those queries back at it. Each step must find exactly what it expects, so a transformer
// that changes this again stops the compile.
const LEGACY_FILTERS = [
  { name: 'ModelrequestsFilterInput', copyOf: 'ModelRequestsFilterInput', fields: ['requestByEmailAndStatus', 'requestByStatus', 'requestByApproverAndStatus'] },
];
let schemaText = assets['schema.graphql'];
for (const { name, copyOf, fields } of LEGACY_FILTERS) {
  if (new RegExp(`^input ${name} \\{`, 'm').test(schemaText)) throw new Error(`the schema defines ${name} already; drop its compatibility step`);
  const blocks = schemaText.match(new RegExp(`^input ${copyOf} \\{\\n[^}]*\\n\\}\\n`, 'gm')) || [];
  if (blocks.length !== 1) throw new Error(`expected one input ${copyOf}, found ${blocks.length}`);
  for (const field of fields) {
    const line = new RegExp(`^(  ${field}\\(.*filter: )${copyOf}([,)])`, 'gm');
    const found = (schemaText.match(line) || []).length;
    if (found !== 1) throw new Error(`expected one ${field} taking filter: ${copyOf}, found ${found}`);
    schemaText = schemaText.replace(line, `$1${name}$2`);
  }
  schemaText = schemaText.replace(blocks[0], `${blocks[0]}\n${blocks[0].replace(new RegExp(`\\b${copyOf}\\b`, 'g'), name)}`);
}

// Every operation the web app sends must validate against the compiled schema, with AppSync's own
// scalars and directives declared: the generated ones in src/graphql/{queries,mutations,subscriptions}.js
// and the ones its components write inline. One generated operation is already invalid against the
// schema upstream deploys, and the app sends its own inline version instead; it must stay invalid,
// so the exception is dropped once upstream regenerates it.
const STALE_IN_UPSTREAM = { 'queries.js:validateRequest': 'Requests/Request.js calls the inline query in Shared/RequestService.js' };
const APPSYNC_SDL = [
  ...['AWSDate', 'AWSTime', 'AWSDateTime', 'AWSTimestamp', 'AWSEmail', 'AWSJSON', 'AWSURL', 'AWSPhone', 'AWSIPAddress'].map((s) => `scalar ${s}`),
  ...['aws_iam', 'aws_api_key', 'aws_oidc', 'aws_lambda'].map((d) => `directive @${d} on OBJECT | FIELD_DEFINITION`),
  'directive @aws_cognito_user_pools(cognito_groups: [String]) on OBJECT | FIELD_DEFINITION',
  'directive @aws_auth(cognito_groups: [String]) on FIELD_DEFINITION',
  'directive @aws_subscribe(mutations: [String]) on FIELD_DEFINITION',
].join('\n');
const appSchema = graphql.buildSchema(`${APPSYNC_SDL}\n${schemaText}`);
const webAppOps = []; // [label, operation text]
for (const f of ['queries.js', 'mutations.js', 'subscriptions.js']) {
  const text = fs.readFileSync(path.join(upstream, 'src/graphql', f), 'utf8');
  for (const [, name, op] of text.matchAll(/export const (\w+) = \/\* GraphQL \*\/ `([^`]*)`/g)) webAppOps.push([`${f}:${name}`, op]);
}
const walk = (d) => fs.readdirSync(d, { withFileTypes: true }).flatMap((e) => (e.isDirectory() ? walk(path.join(d, e.name)) : [path.join(d, e.name)]));
for (const f of walk(path.join(upstream, 'src')).filter((p) => /\.(js|jsx|ts|tsx)$/.test(p) && !p.startsWith(path.join(upstream, 'src/graphql/')))) {
  const text = fs.readFileSync(f, 'utf8');
  for (const m of text.matchAll(/`([^`]*)`/g)) {
    if (!/^\s*(query|mutation|subscription)\b/.test(m[1])) continue;
    const label = `${path.relative(upstream, f)}:${text.slice(0, m.index).split('\n').length}`;
    if (m[1].includes('${')) throw new Error(`${label} builds its operation from parts, so it cannot be checked`);
    webAppOps.push([label, m[1]]);
  }
}
const webAppErrors = [];
for (const [label, op] of webAppOps) {
  const errors = graphql.validate(appSchema, graphql.parse(op));
  if (label in STALE_IN_UPSTREAM) {
    if (errors.length === 0) webAppErrors.push(`${label} validates now; drop it from STALE_IN_UPSTREAM`);
  } else {
    for (const e of errors) webAppErrors.push(`${label}: ${e.message}`);
  }
}
for (const label of Object.keys(STALE_IN_UPSTREAM)) {
  if (!webAppOps.some(([l]) => l === label)) webAppErrors.push(`${label} is gone; drop it from STALE_IN_UPSTREAM`);
}
const webAppOperations = webAppOps.length;
if (webAppOperations < 50) throw new Error(`found only ${webAppOperations} operations in the web app`);
if (webAppErrors.length) throw new Error(`the web app's operations do not validate:\n${webAppErrors.join('\n')}`);

// --- write ------------------------------------------------------------------

const sortKeys = (o) => Object.fromEntries(Object.keys(o).sort().map((k) => [k, o[k]]));
for (const k of Object.keys(manifest)) manifest[k] = sortKeys(manifest[k]);

fs.rmSync(outDir, { recursive: true, force: true });
fs.mkdirSync(path.join(outDir, 'templates'), { recursive: true });
fs.writeFileSync(path.join(outDir, 'schema.graphql'), schemaText);
for (const [rel, content] of Object.entries(templates)) {
  const target = path.join(outDir, 'templates', rel);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, content);
}
fs.writeFileSync(path.join(outDir, 'manifest.json'), `${JSON.stringify(manifest, null, 2)}\n`);

if (requestLinesDropped === 0) throw new Error('no Lambda invoke template was found');
console.log(
  `tables=${Object.keys(manifest.tables).length} data_sources=${Object.keys(manifest.data_sources).length} ` +
    `functions=${Object.keys(manifest.functions).length} resolvers=${Object.keys(manifest.resolvers).length} templates=${Object.keys(templates).length} ` +
    `web_app_operations=${webAppOperations}`,
);
