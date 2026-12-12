#!/usr/bin/env zsh
# =============================================================================
# Deploy Cue FastAPI backend to Vercel
# =============================================================================
set -euo pipefail

SERVER_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SERVER_DIR"

echo "=============================================="
echo "  Cue Backend -> Vercel Deploy"
echo "=============================================="
echo ""

# --- 1. Check Vercel CLI -----------------------------------------------------
if ! command -v vercel &> /dev/null; then
  echo "Vercel CLI not found. Installing..."
  npm install -g vercel@latest
fi
echo "Vercel CLI: $(vercel --version)"

# --- 2. Login ----------------------------------------------------------------
echo ""
echo "Logging into Vercel..."
vercel login

# --- 3. Link project ---------------------------------------------------------
echo ""
echo "Linking Vercel project..."
vercel link --yes

# --- 4. Environment variables ------------------------------------------------
echo ""
echo "Setting environment variables on Vercel..."
echo ""

# Read from .env if it exists, otherwise prompt
ENV_FILE=".env"
if [ -f "$ENV_FILE" ]; then
  echo "Found .env — will import variables from it."
  echo ""
fi

# List of variables we need
VARS=(
  "LLM_PROVIDER"
  "LLM_MODEL"
  "LLM_BASE_URL"
  "OPENAI_API_KEY"
  "ANTHROPIC_API_KEY"
  "GOOGLE_API_KEY"
  "CUE_API_KEY"
  "CUE_USER_NAME"
  "LOG_LEVEL"
)

for var in "${VARS[@]}"; do
  # Try to read from .env first
  val=""
  if [ -f "$ENV_FILE" ]; then
    val=$(grep -E "^${var}=" "$ENV_FILE" 2>/dev/null | cut -d= -f2- | sed 's/^"//;s/"$//') || true
  fi

  if [ -n "$val" ]; then
    echo "Setting $var (from .env)..."
    vercel env add "$var" production <<< "$val" || true
  else
    echo -n "Enter value for $var (or leave blank to skip): "
    read -r val
    if [ -n "$val" ]; then
      vercel env add "$var" production <<< "$val" || true
    fi
  fi
done

echo ""
echo "Environment variables set."

# --- 5. Deploy ---------------------------------------------------------------
echo ""
echo "Deploying to Vercel..."
vercel --prod

echo ""
echo "=============================================="
echo "  Deploy complete!"
echo "=============================================="
echo ""
echo "Your backend is live. Get the URL with:"
echo "  vercel ls"
echo ""
echo "Then update your iOS app's server URL to point to it."
echo ""
