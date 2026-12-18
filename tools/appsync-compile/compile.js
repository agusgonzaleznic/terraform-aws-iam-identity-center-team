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
// The transformer version is the one the Amplify CLI itself runs: amplify-category-api, which CLI
// 14.0.0 installs, pins @aws-amplify/graphql-transformer exactly (1.8.7 in 5.15.8, the npm dist-tag
// api-plugin-stable). A newer transformer generates different pipelines from the same schema.

const fs = require('fs');
const path = require('path');
const cdk = require('aws-cdk-lib');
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
      // Two different templates under one name would make one of them silently win.
      if (assets[props.fileName] !== undefined && assets[props.fileName] !== props.fileContent) {
        throw new Error(`two different templates are both named ${props.fileName}`);
      }
      assets[props.fileName] = props.fileContent;
      return { assetHash: 'x', httpUrl: `https://ASSET/${props.fileName}`, s3BucketName: 'ASSET', s3ObjectKey: props.fileName, s3ObjectUrl: `s3://ASSET/${props.fileName}` };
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
// The one deliberate change to what the transformer generates. Its Lambda invoke template passes the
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

// --- write ------------------------------------------------------------------

const sortKeys = (o) => Object.fromEntries(Object.keys(o).sort().map((k) => [k, o[k]]));
for (const k of Object.keys(manifest)) manifest[k] = sortKeys(manifest[k]);

fs.rmSync(outDir, { recursive: true, force: true });
fs.mkdirSync(path.join(outDir, 'templates'), { recursive: true });
fs.writeFileSync(path.join(outDir, 'schema.graphql'), assets['schema.graphql']);
for (const [rel, content] of Object.entries(templates)) {
  const target = path.join(outDir, 'templates', rel);
  fs.mkdirSync(path.dirname(target), { recursive: true });
  fs.writeFileSync(target, content);
}
fs.writeFileSync(path.join(outDir, 'manifest.json'), `${JSON.stringify(manifest, null, 2)}\n`);

if (requestLinesDropped === 0) throw new Error('no Lambda invoke template was found');
console.log(
  `tables=${Object.keys(manifest.tables).length} data_sources=${Object.keys(manifest.data_sources).length} ` +
    `functions=${Object.keys(manifest.functions).length} resolvers=${Object.keys(manifest.resolvers).length} templates=${Object.keys(templates).length}`,
);
