#!/usr/bin/env bash
set -euo pipefail

# ==========================================================
# ELBv2 Backup Script (ALB / NLB / GWLB)
# Exports:
# - Load Balancer config
# - LB attributes
# - Tags
# - Security Groups & Subnets
# - Listeners
# - Listener Rules
# - Target Groups
# - Target Group attributes
# - Registered targets
#
# Requirements:
#   awscli v2
#   jq
#
# Usage:
#   ./backup-elbv2.sh
#   AWS_REGION=ap-south-1 ./backup-elbv2.sh
#   REGIONS="ap-south-1 us-east-1" ./backup-elbv2.sh
#   ./backup-elbv2.sh <lb-arn-1> <lb-arn-2>
# ==========================================================

timestamp="$(date -u +'%Y%m%dT%H%M%SZ')"
account_id="$(aws sts get-caller-identity --query Account --output text)"
default_region="${AWS_REGION:-$(aws configure get region || true)}"
backup_root="elbv2-backup-${account_id}-${timestamp}"

mkdir -p "${backup_root}"

# Multi-region support
if [[ -n "${REGIONS:-}" ]]; then
  read -r -a REGION_LIST <<< "$REGIONS"
else
  REGION_LIST=("${default_region:-ap-south-1}")
fi

echo "Account: ${account_id}"
echo "Regions: ${REGION_LIST[*]}"
echo "Output:  ${backup_root}"
echo

# Merge jq objects
jqmerge() { jq -s 'reduce .[] as $d ({}; . * $d)'; }

for region in "${REGION_LIST[@]}"; do
  echo "▶ Region: ${region}"
  region_dir="${backup_root}/${region}"
  mkdir -p "${region_dir}"

  # Load Balancers selection
  if [[ $# -gt 0 ]]; then
    LB_ARNS=("$@")
  else
    mapfile -t LB_ARNS < <(
      aws elbv2 describe-load-balancers \
        --region "$region" \
        --query 'LoadBalancers[].LoadBalancerArn' \
        --output text | tr '\t' '\n'
    )
  fi

  [[ ${#LB_ARNS[@]} -eq 0 ]] && echo "  (No load balancers found)" && continue

  for lb_arn in "${LB_ARNS[@]}"; do
    echo "  • Exporting: $lb_arn"

    lb_json="$(aws elbv2 describe-load-balancers \
      --region "$region" \
      --load-balancer-arns "$lb_arn" | jq '.LoadBalancers[0]')"

    lb_name="$(jq -r '.LoadBalancerName' <<< "$lb_json")"
    lb_type="$(jq -r '.Type' <<< "$lb_json")"

    lb_attrs="$(aws elbv2 describe-load-balancer-attributes \
      --region "$region" \
      --load-balancer-arn "$lb_arn" | jq '.Attributes')"

    lb_tags="$(aws elbv2 describe-tags \
      --region "$region" \
      --resource-arns "$lb_arn" | jq '.TagDescriptions[0].Tags')"

    # Security Groups
    sg_ids="$(jq -r '.SecurityGroups[]?' <<< "$lb_json")"
    if [[ -n "$sg_ids" ]]; then
      sg_desc="$(aws ec2 describe-security-groups \
        --region "$region" \
        --group-ids $sg_ids | jq '.SecurityGroups')"
    else
      sg_desc='[]'
    fi

    # Subnets
    subnet_ids="$(jq -r '.AvailabilityZones[].SubnetId' <<< "$lb_json")"
    subnet_desc="$(aws ec2 describe-subnets \
      --region "$region" \
      --subnet-ids $subnet_ids | jq '.Subnets')"

    # Listeners
    listeners="$(aws elbv2 describe-listeners \
      --region "$region" \
      --load-balancer-arn "$lb_arn" | jq '.Listeners')"

    # Listener rules
    rules_map="$(jq -r '.[].ListenerArn' <<< "$listeners" | while read -r larn; do
      rules="$(aws elbv2 describe-rules \
        --region "$region" \
        --listener-arn "$larn" | jq '.Rules')"
      jq -n --arg k "$larn" --argjson v "$rules" '{($k):$v}'
    done | jqmerge)"

    # Target Groups
    mapfile -t TG_ARNS < <(
      aws elbv2 describe-target-groups \
        --region "$region" \
        --load-balancer-arn "$lb_arn" \
        --query 'TargetGroups[].TargetGroupArn' \
        --output text | tr '\t' '\n'
    )

    tg_objects='[]'
    for tg_arn in "${TG_ARNS[@]}"; do
      tg_desc="$(aws elbv2 describe-target-groups \
        --region "$region" \
        --target-group-arns "$tg_arn" | jq '.TargetGroups[0]')"

      tg_attrs="$(aws elbv2 describe-target-group-attributes \
        --region "$region" \
        --target-group-arn "$tg_arn" | jq '.Attributes')"

      tg_tags="$(aws elbv2 describe-tags \
        --region "$region" \
        --resource-arns "$tg_arn" | jq '.TagDescriptions[0].Tags')"

      tg_targets="$(aws elbv2 describe-target-health \
        --region "$region" \
        --target-group-arn "$tg_arn" | jq '.TargetHealthDescriptions')"

      tg_obj="$(jq -n \
        --argjson d "$tg_desc" \
        --argjson a "$tg_attrs" \
        --argjson t "$tg_tags" \
        --argjson r "$tg_targets" \
        '{description:$d, attributes:$a, tags:$t, registeredTargets:$r}')"

      tg_objects="$(jq --argjson o "$tg_obj" '. + [$o]' <<< "$tg_objects")"
    done

    # Final manifest
    manifest="$(jq -n \
      --arg acc "$account_id" \
      --arg reg "$region" \
      --arg ts "$timestamp" \
      --arg arn "$lb_arn" \
      --arg name "$lb_name" \
      --arg type "$lb_type" \
      --argjson lb "$lb_json" \
      --argjson lba "$lb_attrs" \
      --argjson lbt "$lb_tags" \
      --argjson sgs "$sg_desc" \
      --argjson subs "$subnet_desc" \
      --argjson lst "$listeners" \
      --argjson rules "$rules_map" \
      --argjson tgs "$tg_objects" \
      '{
        accountId:$acc,
        region:$reg,
        exportedAt:$ts,
        loadBalancerArn:$arn,
        loadBalancerName:$name,
        loadBalancerType:$type,
        loadBalancer:$lb,
        loadBalancerAttributes:$lba,
        loadBalancerTags:$lbt,
        securityGroups:$sgs,
        subnets:$subs,
        listeners:$lst,
        rulesByListener:$rules,
        targetGroups:$tgs
      }')"

    out="${region_dir}/${lb_name}-${lb_type}.json"
    echo "$manifest" > "$out"
    echo "    → $out"
  done
done

echo
echo "✅ Backup complete in: ${backup_root}"
