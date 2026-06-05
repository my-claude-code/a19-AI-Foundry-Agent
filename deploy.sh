#!/bin/bash
# Run this after terraform apply.
# Creates the AI Foundry agent, stores its ID, then deploys the function code.
set -euo pipefail

FUNCTION_APP="fn-agent-a19-ivansto"
RG="rg-a19-agent"
OPENAI_ENDPOINT=$(terraform output -raw openai_endpoint)
DEPLOYMENT="gpt-4o"

echo "==> Getting Azure OpenAI API key..."
OPENAI_KEY=$(az cognitiveservices account keys list \
    --resource-group "$RG" \
    --name "openai-a19-ivansto" \
    --query key1 -o tsv)

echo "==> Creating AI Foundry Agent..."
AGENT_RESPONSE=$(curl -s -X POST \
    "${OPENAI_ENDPOINT}openai/assistants?api-version=2024-05-01-preview" \
    -H "api-key: $OPENAI_KEY" \
    -H "Content-Type: application/json" \
    -H "OpenAI-Beta: assistants=v2" \
    -d "{
        \"model\": \"$DEPLOYMENT\",
        \"name\": \"VM Script Agent\",
        \"instructions\": \"You are an assistant that manages an Ubuntu server. You have one tool: run_script(script_name). There are exactly three scripts available:\\n- user.sh: creates a random user on the server\\n- file.sh: creates a random file in /home/ivansto/scripts/\\n- folder.sh: creates a random folder in /home/ivansto/scripts/\\nWhen the user sends a message, decide which script fits the request and call run_script with the correct name. Always tell the user what was created.\",
        \"tools\": [{
            \"type\": \"function\",
            \"function\": {
                \"name\": \"run_script\",
                \"description\": \"Runs one of the three available scripts on the Ubuntu server and returns the output.\",
                \"parameters\": {
                    \"type\": \"object\",
                    \"properties\": {
                        \"script_name\": {
                            \"type\": \"string\",
                            \"enum\": [\"user.sh\", \"file.sh\", \"folder.sh\"],
                            \"description\": \"The script to run\"
                        }
                    },
                    \"required\": [\"script_name\"]
                }
            }
        }]
    }")

echo "Agent API response: $AGENT_RESPONSE"
AGENT_ID=$(echo "$AGENT_RESPONSE" | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])")
echo "Agent created: $AGENT_ID"

echo "==> Storing agent ID in Function App settings..."
az functionapp config appsettings set \
    --resource-group "$RG" \
    --name "$FUNCTION_APP" \
    --settings "AGENT_ID=$AGENT_ID" \
    --output none

echo "==> Packaging and deploying function code..."
cd function_app
zip -r ../function.zip . --exclude "*.pyc" --exclude "*__pycache__*"
cd ..

az functionapp deployment source config-zip \
    --resource-group "$RG" \
    --name "$FUNCTION_APP" \
    --src function.zip

rm -f function.zip

echo ""
echo "==> Getting function key..."
FUNCTION_KEY=$(az functionapp keys list \
    --resource-group "$RG" \
    --name "$FUNCTION_APP" \
    --query "functionKeys.default" -o tsv)

FUNCTION_URL="https://$FUNCTION_APP.azurewebsites.net/api/run-agent"

echo ""
echo "============================================================"
echo " Deployed! Agent ID: $AGENT_ID"
echo "============================================================"
echo ""
echo "--- Create a user ---"
echo "curl -X POST \"$FUNCTION_URL?code=$FUNCTION_KEY\" \\"
echo "     -H \"Content-Type: application/json\" \\"
echo "     -d '{\"message\": \"create a new user on the server\"}'"
echo ""
echo "--- Create a file ---"
echo "curl -X POST \"$FUNCTION_URL?code=$FUNCTION_KEY\" \\"
echo "     -H \"Content-Type: application/json\" \\"
echo "     -d '{\"message\": \"make a new file\"}'"
echo ""
echo "--- Create a folder ---"
echo "curl -X POST \"$FUNCTION_URL?code=$FUNCTION_KEY\" \\"
echo "     -H \"Content-Type: application/json\" \\"
echo "     -d '{\"message\": \"create a folder\"}'"
echo "============================================================"
