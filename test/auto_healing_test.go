// Requires real AWS credentials — it provisions and destroys actual
// infrastructure (an EC2 instance, Lambda, DynamoDB table, etc.) via
// examples/basic. Run on releases, not on every commit:
//
//	cd test && go test -v -timeout 30m
package test

import (
	"testing"

	"github.com/gruntwork-io/terratest/modules/terraform"
	"github.com/stretchr/testify/assert"
)

func TestAutoHealingBasicExample(t *testing.T) {
	t.Parallel()

	name := "tftest-auto-healing"

	opts := &terraform.Options{
		TerraformDir: "../examples/basic",
		Vars: map[string]interface{}{
			"name": name,
		},
	}

	defer terraform.Destroy(t, opts)
	terraform.InitAndApply(t, opts)

	assert.Equal(t, name+"-auto-healer", terraform.Output(t, opts, "lambda_function_name"))
	assert.Equal(t, "/"+name+"/auto-healing/enabled", terraform.Output(t, opts, "ssm_parameter_name"))
	assert.Equal(t, name+"-auto-healing", terraform.Output(t, opts, "dashboard_name"))
}
