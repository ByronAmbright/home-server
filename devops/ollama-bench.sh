#!/usr/bin/env bash
set -euo pipefail

HOST="${OLLAMA_HOST:-http://localhost:11434}"
CTX="${CTX:-4096}"              # Context window passed as num_ctx (must be <= model max)
GEN="${GEN:-256}"              # Tokens generated per request
WARMUP="${WARMUP:-1}"          # Throwaway request before measuring
TIMEOUT="${TIMEOUT:-1800}"
TOKENS="${TOKENS:-5000}"        # Target prompt size. Never trusted for reported
                                   # numbers: the real size is prompt_eval_count,
                                   # which Ollama reports after each request.
# NUM_GPU_VALUES_DEFAULT=(25 50 75 90 100)  # GPU allocation values to test
NUM_GPU_VALUES=()  # GPU allocation values to test

MODELS=(
  qwen3:8b gpt-oss:20b qwen2.5-coder:7b qwen2.5-coder:14b qwen2.5vl:7b
  qwen3-coder:30b qwen4:35b-a3b-q4_K_M phi4:14b tinyllama:1.1b mistral-nemo:12b
  gemma4:12b gemma4:e4b deepseek-coder:6.7b llama3.1:8b mistral:7b
  qwen2.5-coder:1.5b qwen2.5-coder:3b deepseek-r1:8b deepseek-r1:14b
)
[ $# -gt 0 ] && MODELS=("$@")

# Repeated filler sentence; prompt length is controlled in real tokens, not chars.
SENT="The quick brown fox jumps over the lazy dog while a server racks up tokens. "

# Real token counting via Ollama's own tokenizer (/api/count_tokens).
# Prints the token count, or fails (non-zero) if the endpoint is unavailable.
count_tokens() {
  local out
  out=$(curl -s --max-time "$TIMEOUT" "$HOST/api/count_tokens" \
        -d "$(jq -n --arg m "$1" --arg p "$2" '{model:$m, prompt:$p}')") || return 1
  jq -er '.count' <<<"$out" 2>/dev/null
}

# Build a prompt as close to $2 tokens as possible without exceeding $3 tokens,
# using the model's real tokenizer. Binary-searches the character length of a
# repeated-sentence prompt. Falls back to a conservative 4 chars/token estimate
# if /api/count_tokens is unavailable.
build_prompt() {
  local model=$1 target=$2 max=$3
  local prompt="" guess=$(( target * 4 )) actual lo hi mid best

  [ "$guess" -lt 64 ] && guess=64
  while [ "${#prompt}" -lt "$guess" ]; do prompt+="$SENT"; done

  if actual=$(count_tokens "$model" "$prompt"); then
    lo=0; hi=${#prompt}; best=0
    while [ "$lo" -le "$hi" ]; do
      mid=$(( (lo + hi) / 2 ))
      if [ "$mid" -gt 0 ] && actual=$(count_tokens "$model" "${prompt:0:$mid}") && [ "$actual" -le "$max" ]; then
        best=$mid; lo=$((mid + 1))
      else
        hi=$((mid - 1))
      fi
    done
    prompt="${prompt:0:$best}"
  fi
  printf '%s' "$prompt"
}

# One generate request; prints the raw JSON response.
generate() {  # $1=model $2=prompt $3=num_ctx $4=num_predict $5=num_gpu
  if [ -z "$5" ]; then
    curl -s --max-time "$TIMEOUT" "$HOST/api/generate" \
      -d "$(jq -n --arg m "$1" --arg p "$2" --argjson c "$3" --argjson n "$4" \
        '{model:$m, prompt:$p, stream:false, keep_alive:"30m",
          options:{num_ctx:$c, num_predict:$n, temperature:0}}')"
  else
    curl -s --max-time "$TIMEOUT" "$HOST/api/generate" \
      -d "$(jq -n --arg m "$1" --arg p "$2" --argjson c "$3" --argjson n "$4" --argjson g "$5" \
        '{model:$m, prompt:$p, stream:false, keep_alive:"30m",
          options:{num_ctx:$c, num_predict:$n, num_gpu:$g, temperature:0}}')"
  fi
}

check_response() {  # die loudly if ollama returned an error
  if grep -q '"error"' <<<"$1"; then
    echo "ERROR: $1" >&2; return 1
  fi
}

echo "Target prompt: $TOKENS tokens | context: $CTX | generate: $GEN"
echo "(actual prompt size = prompt_eval_count reported by Ollama, per model)"
echo "Using multiple passes for more stable measurements"

printf "%-30s %14s %14s %10s %20s %6s %10s %10s %10s %10s\n" "MODEL" "PREFILL t/s" "DECODE t/s" "PROMPT TOK" "GPU MEMORY" "SIZE" "CPU" "GPU" "CONTEXT" "NUM_GPU"
printf "%s\n" "-------------------------------------------------------------------------------------------------------------------------------------------------------------------"

# Main benchmark loop with GPU sweep and multiple passes
for m in "${MODELS[@]}"; do
  # Size the prompt in real tokens and clamp it so prompt + generation fits in
  # the context window. This is what fixes "the prompt is longer than the
  # context length" errors (e.g. qwen4:35b-a3b-q4_K_M): Ollama errors instead
  # of truncating, so the prompt must provably fit.
  max_prompt=$(( CTX - GEN ))
  [ "$max_prompt" -lt 1 ] && max_prompt=1
  prompt=$(build_prompt "$m" "$TOKENS" "$max_prompt")

    # Run without GPU allocation
    num_gpu=""
    # Run 3 passes and take the average for more stable measurements
    prefills=()
    decodes=()
    
    for pass in 1 2 3; do
      # Warmup: load model + populate cache, discard (only on first pass)
      if [ "$pass" -eq 1 ] && [ "$WARMUP" -ge 1 ]; then
        generate "$m" "$prompt" "$CTX" 1 "" >/dev/null || true
      fi

      # First measured pass
      r=$(generate "$m" "$prompt" "$CTX" "$GEN" "")

      # Safety net: if the server still rejects the prompt length (e.g. the model's
      # effective context is smaller than CTX), shrink the prompt and retry.
      attempts=0
      while grep -q 'longer than the context length' <<<"$r" && [ "$attempts" -lt 3 ]; do
        attempts=$((attempts + 1))
        prompt="${prompt:0:$(( ${#prompt} / 2 ))}"
        pass_prompt="Run $pass-$RANDOM: $prompt"
        r=$(generate "$m" "$pass_prompt" "$CTX" "$GEN" "")
        # r=$(generate "$m" "$prompt" "$CTX" "$GEN" "")
      done

      check_response "$r" || continue

      # Decode rate from the *second* request is more honest; do a 2nd measured pass
      r2=$(generate "$m" "$prompt" "$CTX" "$GEN" "")

      # Trust the server-reported counts, not our estimates:
      # pec (prompt_eval_count) is the real prompt size that was evaluated.
      pec=$(jq -r '.prompt_eval_count // 0' <<<"$r")
      ped=$(jq -r '.prompt_eval_duration // 0' <<<"$r")   # nanoseconds
      ec2=$(jq -r '.eval_count // 0' <<<"$r2")
      ed2=$(jq -r '.eval_duration // 0' <<<"$r2")

      # Calculate rates for this pass
      pre_rate=0
      gen_rate=0
      if [ "$ped" -gt 0 ]; then
        pre_rate=$(( pec * 1000000000 / ped ))
      fi
      if [ "$ed2" -gt 0 ]; then
        gen_rate=$(( ec2 * 1000000000 / ed2 ))
      fi
      
      # Store results for this pass
      prefills+=("$pre_rate")
      decodes+=("$gen_rate")
    done

    # Calculate average of the three passes
    avg_pre=0
    avg_gen=0
    
    if [ ${#prefills[@]} -eq 3 ]; then
      avg_pre=$(( (${prefills[0]} + ${prefills[1]} + ${prefills[2]}) / 3 ))
    fi
    
    if [ ${#decodes[@]} -eq 3 ]; then
      avg_gen=$(( (${decodes[0]} + ${decodes[1]} + ${decodes[2]}) / 3 ))
    fi

    # Get VRAM info (simple fallback)
    if command -v nvidia-smi >/dev/null 2>&1; then
      vram_output=$(nvidia-smi --query-gpu=index,memory.used --format=csv,noheader,nounits 2>/dev/null | tr -d ' ') || vram_output=""
      vram_usage=""
      while IFS=',' read -r gpu_id mem_used; do
        [ -n "$gpu_id" ] || continue
        if [ -n "$vram_usage" ]; then
          vram_usage="$vram_usage, GPU${gpu_id}:${mem_used}MB"
        else
          vram_usage="GPU${gpu_id}:${mem_used}MB"
        fi
      done <<< "$vram_output"
      [ -n "$vram_usage" ] || vram_usage="N/A"
    else
      vram_usage="N/A"
    fi

    # Get container info if docker is available
    size="N/A"
    processor="N/A"
    context="N/A"
    cpu_usage="N/A"
    gpu_usage="N/A"
    if command -v docker >/dev/null 2>&1; then
      # Try to get ollama container info
      if docker ps --format "{{.Names}}" | grep -q "ollama"; then
        container_name=$(docker ps --format "{{.Names}}" | grep "ollama" | head -1)
        if [ -n "$container_name" ]; then
          # Get model information from ollama container
          model_info=$(docker exec "$container_name" ollama ps 2>/dev/null | tail -n +2 | head -1)
          if [ -n "$model_info" ]; then
            size=$(echo "$model_info" | awk '{print $3 $4}')
            processor=$(echo "$model_info" | awk '{print $5$6}')
            context=$(echo "$model_info" | awk '{print $7}')

            # Split processor usage into separate CPU and GPU columns
            cpu_usage="N/A"
            gpu_usage="N/A"
            if [[ $processor =~ ([0-9]+)%\/([0-9]+)%[A-Z]+\/[A-Z]+ ]]; then
              # Format: "X%/Y% CPU/GPU" 
              cpu_usage="${BASH_REMATCH[1]}%"
              gpu_usage="${BASH_REMATCH[2]}%"
            elif [[ $processor =~ ([0-9]+)%[A-Z]+ ]]; then
              # Format: "Z% GPU" (only GPU usage)
              gpu_usage="${BASH_REMATCH[1]}%"
            fi
            
          fi
        fi
      fi
    fi

    awk -v m="$m" -v pc="$pec" -v pd="0" -v ec="0" -v ed="0" -v vram="$vram_usage" -v sz="$size" -v proc="$processor" -v ctx="$context" -v cpu="$cpu_usage" -v gpu="$gpu_usage" -v num_gpu="" -v pre="$avg_pre" -v gen="$avg_gen" 'BEGIN{
      printf "%-30s %11.1f t/s %11.1f t/s %10s %20s %6s %10s %10s %10s %10s\n", m, pre, gen, pc, vram, sz, cpu, gpu, ctx, "N/A";
      printf "%s,%.1f,%.1f,%s,%s,%s,%s,%s,%s,%s\n", m, pre, gen, pc, vram, sz, cpu, gpu, ctx, "N/A" >> "bench-results.csv" }'
done