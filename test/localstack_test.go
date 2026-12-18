// Package test applies the module to LocalStack with Terratest and checks what was created.
//
// Start LocalStack first (the image with the paid services: Cognito, AppSync and Amplify are not in
// the free one), then:
//
//	cd test && go test -v -timeout 45m ./...
//
// Environment:
//
//	LOCALSTACK_ENDPOINT   where LocalStack listens, default http://localhost:4566
//	TERRAFORM_BINARY      terraform (default) or tofu
//
// The suite applies examples/localstack once, under a random name, runs every check against that one
// deployment and destroys it at the end.
package test

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/aws/aws-sdk-go-v2/aws"
	"github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/credentials"
	"github.com/aws/aws-sdk-go-v2/service/appsync"
	appsynctypes "github.com/aws/aws-sdk-go-v2/service/appsync/types"
	"github.com/aws/aws-sdk-go-v2/service/cloudwatchlogs"
	cognito "github.com/aws/aws-sdk-go-v2/service/cognitoidentityprovider"
	cognitotypes "github.com/aws/aws-sdk-go-v2/service/cognitoidentityprovider/types"
	"github.com/aws/aws-sdk-go-v2/service/dynamodb"
	ddbtypes "github.com/aws/aws-sdk-go-v2/service/dynamodb/types"
	"github.com/aws/aws-sdk-go-v2/service/iam"
	"github.com/aws/aws-sdk-go-v2/service/kms"
	"github.com/aws/aws-sdk-go-v2/service/lambda"
	lambdatypes "github.com/aws/aws-sdk-go-v2/service/lambda/types"
	"github.com/aws/aws-sdk-go-v2/service/sfn"
	sfntypes "github.com/aws/aws-sdk-go-v2/service/sfn/types"
	"github.com/aws/aws-sdk-go-v2/service/sns"
	"github.com/aws/aws-sdk-go-v2/service/sqs"
	sqstypes "github.com/aws/aws-sdk-go-v2/service/sqs/types"
	"github.com/gruntwork-io/terratest/modules/random"
	"github.com/gruntwork-io/terratest/modules/terraform"
	teststructure "github.com/gruntwork-io/terratest/modules/test-structure"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

const region = "us-east-1"

// manifest is the part of appsync/manifest.json the checks need.
type manifest struct {
	DataSources map[string]struct {
		Type     string `json:"type"`
		Function string `json:"function"`
	} `json:"data_sources"`
	Functions map[string]struct {
		DataSource string `json:"data_source"`
	} `json:"functions"`
	Resolvers map[string]struct {
		Type      string   `json:"type"`
		Field     string   `json:"field"`
		Functions []string `json:"functions"`
	} `json:"resolvers"`
	Tables map[string]struct {
		GlobalSecondaryIndexes []struct {
			Name string `json:"name"`
		} `json:"global_secondary_indexes"`
		TTLAttribute *string `json:"ttl_attribute"`
	} `json:"tables"`
}

// expected holds what the module should create from the manifest and lambda/src, computed the way
// appsync.tf does: a Lambda data source whose function upstream never ships is left out, with the
// pipeline functions and resolvers that depend on it.
type expected struct {
	lambdas     []string
	dataSources int
	functions   int
	resolvers   map[string][]string // GraphQL type -> fields
	manifest    manifest
}

func loadExpected(t *testing.T, root string) expected {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join(root, "appsync", "manifest.json"))
	require.NoError(t, err)
	var m manifest
	require.NoError(t, json.Unmarshal(raw, &m))

	entries, err := os.ReadDir(filepath.Join(root, "lambda", "src"))
	require.NoError(t, err)
	shipped := map[string]bool{}
	e := expected{resolvers: map[string][]string{}, manifest: m}
	for _, entry := range entries {
		if entry.IsDir() {
			shipped[entry.Name()] = true
			e.lambdas = append(e.lambdas, entry.Name())
		}
	}

	keptSources := map[string]bool{}
	for name, ds := range m.DataSources {
		if ds.Type != "AWS_LAMBDA" || shipped[ds.Function] {
			keptSources[name] = true
		}
	}
	keptFunctions := map[string]bool{}
	for name, fn := range m.Functions {
		if keptSources[fn.DataSource] {
			keptFunctions[name] = true
		}
	}
	for _, r := range m.Resolvers {
		complete := true
		for _, fn := range r.Functions {
			complete = complete && keptFunctions[fn]
		}
		if complete {
			e.resolvers[r.Type] = append(e.resolvers[r.Type], r.Field)
		}
	}
	e.dataSources = len(keptSources)
	e.functions = len(keptFunctions)
	return e
}

func awsConfig(t *testing.T, endpoint string) aws.Config {
	t.Helper()
	cfg, err := config.LoadDefaultConfig(context.Background(),
		config.WithRegion(region),
		config.WithBaseEndpoint(endpoint),
		config.WithCredentialsProvider(credentials.NewStaticCredentialsProvider("test", "test", "")),
	)
	require.NoError(t, err)
	return cfg
}

func requireLocalStack(t *testing.T, endpoint string) {
	t.Helper()
	client := http.Client{Timeout: 5 * time.Second}
	resp, err := client.Get(endpoint + "/_localstack/health")
	require.NoErrorf(t, err, "LocalStack does not answer at %s. Start it before running the suite.", endpoint)
	defer resp.Body.Close()
	var health struct {
		Edition  string            `json:"edition"`
		Version  string            `json:"version"`
		Services map[string]string `json:"services"`
	}
	require.NoError(t, json.NewDecoder(resp.Body).Decode(&health))
	for _, service := range []string{"cognito-idp", "appsync", "amplify"} {
		require.Containsf(t, health.Services, service,
			"LocalStack %s (%s) has no %s. The module needs the image with the paid services.", health.Version, health.Edition, service)
	}
	t.Logf("LocalStack %s (%s)", health.Version, health.Edition)
}

func TestModuleOnLocalStack(t *testing.T) {
	endpoint := os.Getenv("LOCALSTACK_ENDPOINT")
	if endpoint == "" {
		endpoint = "http://localhost:4566"
	}
	binary := os.Getenv("TERRAFORM_BINARY")
	if binary == "" {
		binary = "terraform"
	}
	requireLocalStack(t, endpoint)

	root, err := filepath.Abs("..")
	require.NoError(t, err)
	want := loadExpected(t, root)

	// A copy, so a run never shares state with another run or with a manual apply of the example.
	dir := teststructure.CopyTerraformFolderToTemp(t, root, "examples/localstack")
	name := "tt" + strings.ToLower(random.UniqueId())

	options := terraform.WithDefaultRetryableErrors(t, &terraform.Options{
		TerraformDir:    dir,
		TerraformBinary: binary,
		Vars: map[string]interface{}{
			"name":                name,
			"localstack_endpoint": endpoint,
		},
		NoColor: true,
	})
	defer terraform.Destroy(t, options)
	terraform.InitAndApply(t, options)

	ctx := context.Background()
	cfg := awsConfig(t, endpoint)
	tables := terraform.OutputMap(t, options, "table_names")
	api := terraform.OutputMap(t, options, "graphql_api")
	saml := terraform.OutputMap(t, options, "saml_application")
	userPoolID := terraform.Output(t, options, "user_pool_id")
	appURL := terraform.Output(t, options, "app_url")
	topicARN := terraform.Output(t, options, "notification_topic_arn")

	kmsClient := kms.NewFromConfig(cfg)
	alias, err := kmsClient.DescribeKey(ctx, &kms.DescribeKeyInput{KeyId: aws.String("alias/" + name)})
	require.NoError(t, err, "the module's key must exist under alias/<name>")
	keyARN := aws.ToString(alias.KeyMetadata.Arn)

	t.Run("outputs describe the SAML application", func(t *testing.T) {
		assert.True(t, strings.HasPrefix(appURL, "https://"), "app_url must be an https URL: %s", appURL)
		assert.Equal(t, "urn:amazon:cognito:sp:"+userPoolID, saml["audience"])
		assert.True(t, strings.HasSuffix(saml["acs_url"], "/saml2/idpresponse"), saml["acs_url"])
		assert.Contains(t, saml["start_url"], "redirect_uri="+appURL)
		assert.Contains(t, saml["start_url"], "idp_identifier=team")
	})

	t.Run("the key rotates", func(t *testing.T) {
		rotation, err := kmsClient.GetKeyRotationStatus(ctx, &kms.GetKeyRotationStatusInput{KeyId: aws.String(keyARN)})
		require.NoError(t, err)
		assert.True(t, rotation.KeyRotationEnabled)
	})

	t.Run("tables match the schema and use the key", func(t *testing.T) {
		client := dynamodb.NewFromConfig(cfg)
		require.Len(t, tables, len(want.manifest.Tables))
		for model, spec := range want.manifest.Tables {
			tableName, ok := tables[model]
			require.Truef(t, ok, "no table for model %s", model)
			assert.Equal(t, name+"-"+model, tableName)

			out, err := client.DescribeTable(ctx, &dynamodb.DescribeTableInput{TableName: aws.String(tableName)})
			require.NoError(t, err)
			table := out.Table

			require.NotNilf(t, table.SSEDescription, "%s has no encryption description", tableName)
			assert.Equal(t, ddbtypes.SSETypeKms, table.SSEDescription.SSEType, tableName)
			assert.Equal(t, keyARN, aws.ToString(table.SSEDescription.KMSMasterKeyArn), tableName)

			require.NotNilf(t, table.StreamSpecification, "%s has no stream", tableName)
			assert.True(t, aws.ToBool(table.StreamSpecification.StreamEnabled), tableName)
			assert.Equal(t, ddbtypes.StreamViewTypeNewAndOldImages, table.StreamSpecification.StreamViewType, tableName)

			assert.Lenf(t, table.GlobalSecondaryIndexes, len(spec.GlobalSecondaryIndexes), "indexes of %s", tableName)
			assert.Equal(t, ddbtypes.BillingModePayPerRequest, table.BillingModeSummary.BillingMode, tableName)

			backups, err := client.DescribeContinuousBackups(ctx, &dynamodb.DescribeContinuousBackupsInput{TableName: aws.String(tableName)})
			require.NoError(t, err)
			assert.Equal(t, ddbtypes.PointInTimeRecoveryStatusEnabled,
				backups.ContinuousBackupsDescription.PointInTimeRecoveryDescription.PointInTimeRecoveryStatus, tableName)

			ttl, err := client.DescribeTimeToLive(ctx, &dynamodb.DescribeTimeToLiveInput{TableName: aws.String(tableName)})
			require.NoError(t, err)
			if spec.TTLAttribute != nil {
				assert.Equal(t, *spec.TTLAttribute, aws.ToString(ttl.TimeToLiveDescription.AttributeName), tableName)
			}
		}
	})

	t.Run("an encrypted table takes and returns an item", func(t *testing.T) {
		client := dynamodb.NewFromConfig(cfg)
		key := map[string]ddbtypes.AttributeValue{"id": &ddbtypes.AttributeValueMemberS{Value: "terratest"}}
		item := map[string]ddbtypes.AttributeValue{
			"id":       key["id"],
			"duration": &ddbtypes.AttributeValueMemberS{Value: "9"},
		}
		_, err := client.PutItem(ctx, &dynamodb.PutItemInput{TableName: aws.String(tables["Settings"]), Item: item})
		require.NoError(t, err)
		got, err := client.GetItem(ctx, &dynamodb.GetItemInput{TableName: aws.String(tables["Settings"]), Key: key, ConsistentRead: aws.Bool(true)})
		require.NoError(t, err)
		require.Contains(t, got.Item, "duration")
		assert.Equal(t, "9", got.Item["duration"].(*ddbtypes.AttributeValueMemberS).Value)
		_, err = client.DeleteItem(ctx, &dynamodb.DeleteItemInput{TableName: aws.String(tables["Settings"]), Key: key})
		require.NoError(t, err)
	})

	var functionARNs map[string]string
	t.Run("functions are hardened", func(t *testing.T) {
		client := lambda.NewFromConfig(cfg)
		functionARNs = map[string]string{}
		pages := lambda.NewListFunctionsPaginator(client, &lambda.ListFunctionsInput{})
		for pages.HasMorePages() {
			page, err := pages.NextPage(ctx)
			require.NoError(t, err)
			for _, fn := range page.Functions {
				fnName := aws.ToString(fn.FunctionName)
				if !strings.HasPrefix(fnName, name+"-") {
					continue
				}
				functionARNs[fnName] = aws.ToString(fn.FunctionArn)
				assert.Equal(t, keyARN, aws.ToString(fn.KMSKeyArn), "%s: environment key", fnName)
				require.NotNilf(t, fn.TracingConfig, "%s: tracing", fnName)
				assert.Equal(t, lambdatypes.TracingModeActive, fn.TracingConfig.Mode, "%s: tracing", fnName)
				require.NotNilf(t, fn.DeadLetterConfig, "%s: dead-letter queue", fnName)
				assert.True(t, strings.HasSuffix(aws.ToString(fn.DeadLetterConfig.TargetArn), ":"+name+"-lambda-dead-letters"), "%s: dead-letter queue", fnName)
				assert.Equal(t, []lambdatypes.Architecture{lambdatypes.ArchitectureArm64}, fn.Architectures, "%s: architecture", fnName)
				assert.Truef(t, strings.HasSuffix(aws.ToString(fn.Role), "/"+fnName+"-lambda"), "%s: its own role, got %s", fnName, aws.ToString(fn.Role))
			}
		}
		assert.Len(t, functionARNs, len(want.lambdas), "one function for each folder in lambda/src")

		mappings, err := client.ListEventSourceMappings(ctx, &lambda.ListEventSourceMappingsInput{})
		require.NoError(t, err)
		triggered := map[string]bool{}
		for _, m := range mappings.EventSourceMappings {
			for fnName, arn := range functionARNs {
				if aws.ToString(m.FunctionArn) != arn {
					continue
				}
				triggered[fnName] = true
				// A stream record that fails every retry must be kept, not dropped.
				if assert.NotNilf(t, m.DestinationConfig, "%s: failure destination", fnName) && assert.NotNil(t, m.DestinationConfig.OnFailure, fnName) {
					assert.True(t, strings.HasSuffix(aws.ToString(m.DestinationConfig.OnFailure.Destination), ":"+name+"-lambda-dead-letters"), fnName)
				}
				assert.EqualValues(t, 3, aws.ToInt32(m.MaximumRetryAttempts), fnName)
			}
		}
		assert.Equal(t, map[string]bool{name + "-Router": true, name + "-getLogs": true}, triggered, "the two stream triggers")
	})

	t.Run("function log groups are encrypted and expire", func(t *testing.T) {
		client := cloudwatchlogs.NewFromConfig(cfg)
		out, err := client.DescribeLogGroups(ctx, &cloudwatchlogs.DescribeLogGroupsInput{LogGroupNamePrefix: aws.String("/aws/lambda/" + name + "-")})
		require.NoError(t, err)
		assert.Len(t, out.LogGroups, len(want.lambdas))
		for _, group := range out.LogGroups {
			assert.Equal(t, keyARN, aws.ToString(group.KmsKeyId), aws.ToString(group.LogGroupName))
			assert.EqualValues(t, 365, aws.ToInt32(group.RetentionInDays), aws.ToString(group.LogGroupName))
		}
	})

	t.Run("five state machines log everything", func(t *testing.T) {
		client := sfn.NewFromConfig(cfg)
		list, err := client.ListStateMachines(ctx, &sfn.ListStateMachinesInput{})
		require.NoError(t, err)
		found := map[string]bool{}
		for _, sm := range list.StateMachines {
			smName := aws.ToString(sm.Name)
			if !strings.HasPrefix(smName, name+"-") {
				continue
			}
			found[strings.TrimPrefix(smName, name+"-")] = true
			desc, err := client.DescribeStateMachine(ctx, &sfn.DescribeStateMachineInput{StateMachineArn: sm.StateMachineArn})
			require.NoError(t, err)
			assert.Equal(t, sfntypes.StateMachineStatusActive, desc.Status, smName)
			require.NotNilf(t, desc.LoggingConfiguration, "%s: logging", smName)
			assert.Equal(t, sfntypes.LogLevelAll, desc.LoggingConfiguration.Level, smName)
			assert.Truef(t, strings.HasSuffix(aws.ToString(desc.RoleArn), "/"+smName+"-sfn"), "%s: its own role", smName)

			// The role that can assign access must be usable by this state machine only.
			role, err := iam.NewFromConfig(cfg).GetRole(ctx, &iam.GetRoleInput{RoleName: aws.String(smName + "-sfn")})
			require.NoError(t, err)
			trust, err := url.QueryUnescape(aws.ToString(role.Role.AssumeRolePolicyDocument))
			require.NoError(t, err)
			assert.Containsf(t, trust, "aws:SourceArn", "%s: trust policy without a source condition", smName)
			assert.Containsf(t, trust, aws.ToString(sm.StateMachineArn), "%s: trust policy not tied to its state machine", smName)
		}
		assert.Equal(t, map[string]bool{"Approval": true, "Schedule": true, "Grant": true, "Revoke": true, "Reject": true}, found)
	})

	t.Run("the API has every resolver of the manifest", func(t *testing.T) {
		client := appsync.NewFromConfig(cfg)
		apiID := api["id"]

		got, err := client.GetGraphqlApi(ctx, &appsync.GetGraphqlApiInput{ApiId: aws.String(apiID)})
		require.NoError(t, err)
		assert.EqualValues(t, "AMAZON_COGNITO_USER_POOLS", got.GraphqlApi.AuthenticationType)
		require.NotNil(t, got.GraphqlApi.UserPoolConfig)
		assert.Equal(t, userPoolID, aws.ToString(got.GraphqlApi.UserPoolConfig.UserPoolId))
		require.Len(t, got.GraphqlApi.AdditionalAuthenticationProviders, 1)
		assert.EqualValues(t, "AWS_IAM", got.GraphqlApi.AdditionalAuthenticationProviders[0].AuthenticationType)
		assert.Equal(t, appsynctypes.GraphQLApiIntrospectionConfigDisabled, got.GraphqlApi.IntrospectionConfig, "introspection must be off")

		sources := 0
		var token *string
		for {
			page, err := client.ListDataSources(ctx, &appsync.ListDataSourcesInput{ApiId: aws.String(apiID), NextToken: token})
			require.NoError(t, err)
			sources += len(page.DataSources)
			if token = page.NextToken; token == nil {
				break
			}
		}
		assert.Equal(t, want.dataSources, sources, "data sources")

		functions := 0
		token = nil
		for {
			page, err := client.ListFunctions(ctx, &appsync.ListFunctionsInput{ApiId: aws.String(apiID), NextToken: token})
			require.NoError(t, err)
			functions += len(page.Functions)
			for _, fn := range page.Functions {
				// The caller's token travels in the request headers. No function may receive them.
				assert.NotContainsf(t, aws.ToString(fn.RequestMappingTemplate), "ctx.request", "%s passes the HTTP request on", aws.ToString(fn.Name))
				assert.NotRegexpf(t, `__[A-Z_]+__`, aws.ToString(fn.RequestMappingTemplate), "%s still has a placeholder", aws.ToString(fn.Name))
			}
			if token = page.NextToken; token == nil {
				break
			}
		}
		assert.Equal(t, want.functions, functions, "pipeline functions")

		adminRole := fmt.Sprintf("%q", name+"-Router-lambda")
		for typeName, fields := range want.resolvers {
			gotFields := []string{}
			token = nil
			for {
				page, err := client.ListResolvers(ctx, &appsync.ListResolversInput{ApiId: aws.String(apiID), TypeName: aws.String(typeName), NextToken: token})
				require.NoError(t, err)
				for _, r := range page.Resolvers {
					gotFields = append(gotFields, aws.ToString(r.FieldName))
					template := aws.ToString(r.RequestMappingTemplate)
					assert.NotRegexpf(t, `__[A-Z_]+__`, template, "%s.%s still has a placeholder", typeName, aws.ToString(r.FieldName))
					assert.Containsf(t, template, adminRole, "%s.%s does not name the router's role as an admin role", typeName, aws.ToString(r.FieldName))
					assert.NotContainsf(t, template, "PreTokenGeneration", "%s.%s: the sign-in trigger must not be an admin role", typeName, aws.ToString(r.FieldName))
				}
				if token = page.NextToken; token == nil {
					break
				}
			}
			assert.ElementsMatchf(t, fields, gotFields, "resolvers of type %s", typeName)
		}
		assert.NotContains(t, want.resolvers["Query"], "updateRequestData", "the resolver of the function upstream never ships")
	})

	t.Run("sign-in is federated only", func(t *testing.T) {
		client := cognito.NewFromConfig(cfg)
		pool, err := client.DescribeUserPool(ctx, &cognito.DescribeUserPoolInput{UserPoolId: aws.String(userPoolID)})
		require.NoError(t, err)
		require.NotNil(t, pool.UserPool.AdminCreateUserConfig)
		assert.True(t, pool.UserPool.AdminCreateUserConfig.AllowAdminCreateUserOnly, "self sign-up must be off")
		require.NotNil(t, pool.UserPool.LambdaConfig)
		assert.Equal(t, functionARNs[name+"-PreTokenGeneration"], aws.ToString(pool.UserPool.LambdaConfig.PreTokenGeneration))

		clients, err := client.ListUserPoolClients(ctx, &cognito.ListUserPoolClientsInput{UserPoolId: aws.String(userPoolID), MaxResults: aws.Int32(10)})
		require.NoError(t, err)
		require.Len(t, clients.UserPoolClients, 1, "only the web client unless machine auth is on")
		web, err := client.DescribeUserPoolClient(ctx, &cognito.DescribeUserPoolClientInput{UserPoolId: aws.String(userPoolID), ClientId: clients.UserPoolClients[0].ClientId})
		require.NoError(t, err)
		c := web.UserPoolClient
		assert.Empty(t, aws.ToString(c.ClientSecret), "the web client has no secret")
		assert.Equal(t, []cognitotypes.OAuthFlowType{cognitotypes.OAuthFlowTypeCode}, c.AllowedOAuthFlows)
		assert.Equal(t, []cognitotypes.ExplicitAuthFlowsType{cognitotypes.ExplicitAuthFlowsTypeAllowRefreshTokenAuth}, c.ExplicitAuthFlows,
			"password and custom sign-in flows must be off")
		assert.EqualValues(t, 60, aws.ToInt32(c.AccessTokenValidity))
		assert.EqualValues(t, 60, aws.ToInt32(c.IdTokenValidity))
		assert.Equal(t, []string{appURL}, c.CallbackURLs)
		assert.Equal(t, []string{appURL}, c.LogoutURLs)
		assert.Equal(t, []string{"COGNITO"}, c.SupportedIdentityProviders, "no SAML provider before the metadata URL is set")

		// LocalStack accepts a SignUp call even with self sign-up off (checked with 2026.12.0), so only
		// the setting is asserted here. The behaviour needs a real account.
	})

	t.Run("the topic and the dead-letter queue use the key", func(t *testing.T) {
		topic, err := sns.NewFromConfig(cfg).GetTopicAttributes(ctx, &sns.GetTopicAttributesInput{TopicArn: aws.String(topicARN)})
		require.NoError(t, err)
		assert.Equal(t, keyARN, topic.Attributes["KmsMasterKeyId"])

		sqsClient := sqs.NewFromConfig(cfg)
		queue, err := sqsClient.GetQueueUrl(ctx, &sqs.GetQueueUrlInput{QueueName: aws.String(name + "-lambda-dead-letters")})
		require.NoError(t, err)
		attrs, err := sqsClient.GetQueueAttributes(ctx, &sqs.GetQueueAttributesInput{
			QueueUrl:       queue.QueueUrl,
			AttributeNames: []sqstypes.QueueAttributeName{sqstypes.QueueAttributeNameKmsMasterKeyId},
		})
		require.NoError(t, err)
		assert.Equal(t, keyARN, attrs.Attributes[string(sqstypes.QueueAttributeNameKmsMasterKeyId)])
	})

	t.Run("a second plan changes nothing", func(t *testing.T) {
		// A copy of the options: with a plan file set, apply and destroy would try to use it too.
		planOptions := *options
		planOptions.PlanFilePath = filepath.Join(dir, "terratest.tfplan")
		plan := terraform.InitAndPlanAndShowWithStruct(t, &planOptions)
		for address, change := range plan.ResourceChangesMap {
			if change.Change.Actions.NoOp() || change.Change.Actions.Read() {
				continue
			}
			// LocalStack does not store a state machine's tracing setting (checked with 2026.12.0), so
			// each plan wants to set it again. On AWS this difference does not exist.
			if change.Type == "aws_sfn_state_machine" && change.Change.Actions.Update() {
				t.Logf("ignoring %s: LocalStack drops tracing_configuration", address)
				continue
			}
			assert.Failf(t, "the plan is not empty", "%s: %v", address, change.Change.Actions)
		}
	})
}
