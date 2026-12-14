#!/usr/bin/env bash
# AWS EC2 Spot helper for building PixelOS 17 (custom_ktm)
# Supports:
#   bash aws_spot_launch.sh prices                  # Compare live global Spot prices & interruption rates
#   bash aws_spot_launch.sh quotas [region]         # Check Spot vCPU quota in target region
#   bash aws_spot_launch.sh launch [region] [type]  # Launch Spot instance (interactive confirm)
#   bash aws_spot_launch.sh status [region]         # List running PixelOS builder instances
#   bash aws_spot_launch.sh terminate [region] [id] # Terminate instance & verify no stray volumes
set -euo pipefail

CMD="${1:-prices}"
REGION="${2:-ap-southeast-3}"
INSTANCE_TYPE="${3:-c7i.16xlarge}"
DISK_GB="${DISK_GB:-550}"
KEY_NAME="${KEY_NAME:-pixelos-ktm-builder}"
SG_NAME="${SG_NAME:-pixelos-ktm-builder-sg}"
TAG_NAME="pixelos-ktm-builder"

case "$CMD" in
  prices)
    python3 - << 'PY'
import urllib.request, json, re

adv = json.loads(urllib.request.urlopen('https://spot-bid-advisor.s3.amazonaws.com/spot-advisor-data.json', timeout=15).read().decode())
ranges = {r['index']: r['label'] for r in adv['ranges']}
meta = adv['instance_types']
raw = urllib.request.urlopen('https://website.spot.ec2.aws.a2z.com/spot.js', timeout=15).read().decode()
spot = json.loads(re.search(r'callback\((.*)\)\s*;?\s*$', raw, re.S).group(1))
target_regions = {
    'us-east-1','us-east-2','us-west-1','us-west-2',
    'ap-south-1','ap-northeast-1','ap-northeast-2','ap-northeast-3',
    'ap-southeast-1','ap-southeast-2','ap-southeast-3',
    'ca-central-1','eu-central-1','eu-west-1','eu-west-2','eu-west-3','eu-north-1','sa-east-1'
}
rows = []
for reg in spot['config']['regions']:
    rn = reg['region']
    if rn not in target_regions:
        continue
    for it in reg['instanceTypes']:
        for sz in it['sizes']:
            sn = sz['size']
            m = meta.get(sn)
            if not m:
                continue
            fam = sn.split('.')[0]
            if fam.endswith(('g','gd','gn')) or fam.startswith(('g','p','inf','trn','dl','vt','f','d','h','t','x','u-','z1d')):
                continue
            if not (32 <= m['cores'] <= 64 and m['ram_gb'] >= 128):
                continue
            for vc in sz['valueColumns']:
                if vc['name'] == 'linux' and vc['prices'].get('USD') not in (None, 'N/A'):
                    ai = adv['spot_advisor'].get(rn, {}).get('Linux', {}).get(sn)
                    if not ai or ai['r'] > 1:
                        continue
                    p = float(vc['prices']['USD'])
                    nvme = ('d' in fam[1:]) or fam.startswith('i')
                    eff = p + (0.0 if nvme else 0.07)
                    rows.append((eff, p, rn, sn, m['cores'], int(m['ram_gb']), 'NVMe' if nvme else '+gp3', ranges[ai['r']]))
rows.sort()
print("Top 15 x86_64 Spot options (32-64 vCPU, >=128GB RAM, interruption <=10%):")
for eff, p, rn, sn, c, r, disk, ir in rows[:15]:
    print(f"  {rn:15s} {sn:15s} {c:2d}c/{r:3d}G  spot=${p:.4f}  eff=${eff:.4f}/hr ({disk})  interr:{ir}")
PY
    ;;

  quotas)
    echo "Checking Spot vCPU quota in $REGION ..."
    aws service-quotas get-service-quota \
      --region "$REGION" \
      --service-code ec2 \
      --quota-code L-34B43A08 \
      --query 'Quota.{Name:QuotaName,Value:Value}' \
      --output table
    ;;

  launch)
    MY_IP="$(curl -fsSL https://checkip.amazonaws.com)/32"
    echo "Detected local public IP: $MY_IP"

    AMI_ID=$(aws ec2 describe-images \
      --region "$REGION" \
      --owners 099720109477 \
      --filters \
        "Name=name,Values=ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*" \
        "Name=state,Values=available" \
      --query 'sort_by(Images, &CreationDate)[-1].ImageId' \
      --output text)
    echo "Ubuntu 24.04 AMI ($REGION): $AMI_ID"

    echo "Current AZ Spot prices for $INSTANCE_TYPE in $REGION:"
    aws ec2 describe-spot-price-history \
      --region "$REGION" \
      --instance-types "$INSTANCE_TYPE" \
      --product-descriptions "Linux/UNIX" \
      --max-results 16 \
      --query 'SpotPriceHistory[*].[AvailabilityZone,SpotPrice]' \
      --output table

    mkdir -p "$HOME/.ssh"
    KEY_FILE="$HOME/.ssh/${KEY_NAME}-${REGION}.pem"
    if ! aws ec2 describe-key-pairs --region "$REGION" --key-names "$KEY_NAME" >/dev/null 2>&1; then
      echo "Creating EC2 key pair $KEY_NAME -> $KEY_FILE"
      aws ec2 create-key-pair --region "$REGION" --key-name "$KEY_NAME" \
        --query 'KeyMaterial' --output text > "$KEY_FILE"
      chmod 600 "$KEY_FILE"
    fi

    SG_ID=$(aws ec2 describe-security-groups --region "$REGION" --group-names "$SG_NAME" \
      --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null || true)
    if [ -z "$SG_ID" ] || [ "$SG_ID" = "None" ]; then
      SG_ID=$(aws ec2 create-security-group --region "$REGION" \
        --group-name "$SG_NAME" \
        --description "PixelOS ktm builder SSH only" \
        --query 'GroupId' --output text)
    fi
    aws ec2 authorize-security-group-ingress --region "$REGION" \
      --group-id "$SG_ID" --protocol tcp --port 22 --cidr "$MY_IP" 2>/dev/null || true

    FAM="${INSTANCE_TYPE%%.*}"
    if [[ "${FAM:1}" == *d* ]] || [[ "$FAM" == i* ]]; then
      ROOT_GB=60
      echo "Instance has local NVMe -> using ${ROOT_GB}GB root gp3 (DeleteOnTermination=true)"
    else
      ROOT_GB="$DISK_GB"
      echo "Instance has no local NVMe -> using ${ROOT_GB}GB root gp3 @ 4000 IOPS / 500MB/s (DeleteOnTermination=true)"
    fi

    read -r -p "Proceed to launch $INSTANCE_TYPE Spot in $REGION? [y/N] " ans
    [[ "$ans" =~ ^[Yy]$ ]] || { echo "Aborted."; exit 0; }

    INST_ID=$(aws ec2 run-instances \
      --region "$REGION" \
      --image-id "$AMI_ID" \
      --instance-type "$INSTANCE_TYPE" \
      --key-name "$KEY_NAME" \
      --security-group-ids "$SG_ID" \
      --instance-market-options '{"MarketType":"spot","SpotOptions":{"SpotInstanceType":"one-time"}}' \
      --block-device-mappings "[{\"DeviceName\":\"/dev/sda1\",\"Ebs\":{\"VolumeSize\":${ROOT_GB},\"VolumeType\":\"gp3\",\"Iops\":4000,\"Throughput\":500,\"DeleteOnTermination\":true}}]" \
      --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${TAG_NAME}}]" \
      --query 'Instances[0].InstanceId' \
      --output text)

    echo "Launched Spot instance: $INST_ID. Waiting for running state..."
    aws ec2 wait instance-running --region "$REGION" --instance-ids "$INST_ID"
    PUB_IP=$(aws ec2 describe-instances --region "$REGION" --instance-ids "$INST_ID" \
      --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)

    echo "=== READY ==="
    echo "Instance ID : $INST_ID"
    echo "Public IP   : $PUB_IP"
    echo "SSH Command : ssh -i $KEY_FILE ubuntu@$PUB_IP"
    ;;

  status)
    aws ec2 describe-instances \
      --region "$REGION" \
      --filters "Name=tag:Name,Values=${TAG_NAME}" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
      --query 'Reservations[*].Instances[*].[InstanceId,InstanceType,State.Name,PublicIpAddress,Placement.AvailabilityZone,LaunchTime]' \
      --output table
    ;;

  terminate)
    INST_ID="${3:?Usage: aws_spot_launch.sh terminate <region> <instance_id>}"
    aws ec2 terminate-instances --region "$REGION" --instance-ids "$INST_ID"
    echo "Waiting for termination..."
    aws ec2 wait instance-terminated --region "$REGION" --instance-ids "$INST_ID"
    echo "Checking for any unattached EBS volumes in $REGION:"
    aws ec2 describe-volumes --region "$REGION" --filters "Name=status,Values=available" \
      --query 'Volumes[*].[VolumeId,Size,State,CreateTime]' --output table
    ;;

  *)
    echo "Usage: $0 {prices|quotas|launch|status|terminate}"
    exit 1
    ;;
esac
