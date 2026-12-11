#!/usr/bin/env bash
# Mint the Amazon Bedrock API key that Atlas Agent Engine memory uses for
# background extraction (the LLM_API_KEY project secret), and upload it.
#
#   ./scripts/bedrock-extraction-key.sh <agentengine target flags>
#   e.g.  ./scripts/bedrock-extraction-key.sh --project-id <project-id>
#         ./scripts/bedrock-extraction-key.sh --context <context>
#
# Run with AWS credentials for the account the workshop deploys to (the same
# ones ./deploy.sh uses). It creates or reuses an IAM user that can do nothing
# but call Claude Haiku 4.5 with a bearer token, mints a Bedrock API key for it
# that expires after KEY_DAYS days (default 30), checks the key against Bedrock's
# Anthropic Messages endpoint, and pipes it to `agentengine secret set` on
# stdin. The key is never printed or written to disk.
#
# When the key expires, extraction stops. To rotate, run this again with the same
# flags, then `agentengine secret sync <same flags> --project-scope`.
set -euo pipefail

[ "$#" -gt 0 ] || { echo "usage: $0 --project-id <id> | --context <ctx>" >&2; exit 2; }
DAYS="${KEY_DAYS:-30}"
REGION="${AWS_REGION:-us-east-1}"
USER_NAME="${EXTRACTION_IAM_USER:-riv-workshop-memory-extraction}"
MODEL="us.anthropic.claude-haiku-4-5-20251001-v1:0"
BASE_URL="https://bedrock-runtime.${REGION}.amazonaws.com/anthropic"

command -v agentengine >/dev/null || { echo "agentengine CLI not on PATH" >&2; exit 1; }
ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
echo "account ${ACCOUNT}, region ${REGION}, IAM user ${USER_NAME}"

if ! aws iam get-user --user-name "$USER_NAME" >/dev/null 2>&1; then
  aws iam create-user --user-name "$USER_NAME" \
    --tags Key=purpose,Value=agent-engine-memory-extraction \
    --query User.Arn --output text
fi

POLICY="$(mktemp)"
trap 'rm -f "$POLICY"' EXIT
cat > "$POLICY" <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {"Sid": "BearerToken", "Effect": "Allow", "Action": "bedrock:CallWithBearerToken", "Resource": "*"},
    {"Sid": "InvokeExtractionModel", "Effect": "Allow",
     "Action": ["bedrock:InvokeModel", "bedrock:InvokeModelWithResponseStream"],
     "Resource": [
       "arn:aws:bedrock:${REGION}:${ACCOUNT}:inference-profile/${MODEL}",
       "arn:aws:bedrock:*::foundation-model/${MODEL#us.}"
     ]}
  ]
}
EOF
aws iam put-user-policy --user-name "$USER_NAME" --policy-name bedrock-extraction-only \
  --policy-document "file://$POLICY"

KEY="$(aws iam create-service-specific-credential --user-name "$USER_NAME" \
  --service-name bedrock.amazonaws.com --credential-age-days "$DAYS" \
  --query ServiceSpecificCredential.ServiceCredentialSecret --output text)"

# A new IAM policy takes a few seconds to apply to bearer-token calls.
echo "checking the key against ${BASE_URL} ..."
for attempt in 1 2 3 4 5 6; do
  CODE="$(curl -s -o /dev/null -w '%{http_code}' -m 60 -X POST "${BASE_URL}/v1/messages" \
    -H 'Content-Type: application/json' -H 'anthropic-version: 2023-06-01' \
    -H @<(printf 'Authorization: Bearer %s\n' "$KEY") \
    -d "{\"model\":\"${MODEL}\",\"max_tokens\":5,\"messages\":[{\"role\":\"user\",\"content\":\"ok\"}]}")"
  [ "$CODE" = 200 ] && break
  sleep 10
done
[ "$CODE" = 200 ] || { echo "Bedrock returned HTTP ${CODE}; is Claude Haiku 4.5 enabled in ${REGION}?" >&2; exit 1; }
echo "Bedrock: HTTP 200"

printf '%s' "$KEY" | agentengine secret set LLM_API_KEY "$@" --project-scope --stdin
unset KEY
echo "LLM_API_KEY set; the key expires in ${DAYS} days."
