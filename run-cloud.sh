# ==============================================================================
# DE 01 (EC2 3-TIER) + CAU 2 (CA MAU & DONG NAM)
# BAN BASH DAN THANG VAO EC2 INSTANCE CONNECT (TREN TRINH DUYET AWS WEB)
# KHONG CAN AWS CLI, KHONG CAN CLOUDSHELL, KHONG CAN COPY FILE LEN MAY THI!
# ==============================================================================
# TRUOC KHI DAN: sua dung ten bucket ban vua tao & upload source.zip len S3:
export SRC_BUCKET="${1:?Cach dung: bash run-cloud.sh <TEN-BUCKET> [REGION] [DOMAIN]}"
export REGION="${2:-ap-southeast-1}"
export DOMAIN="${3:-tuyensinh.bdu-exam.vn}"
export PROJECT="bdu-tuyensinh"
export DB_NAME="todo_db"
export DB_USER="todo_user"
export DB_PASS="BduPass12345!"
# ==============================================================================

bash -euo pipefail <<'MAIN_SCRIPT'
export AWS_DEFAULT_REGION="${REGION}"
export AWS_PAGER=""

echo "=== [1/9] Kiem tra tai khoan AWS & source.zip ==="
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
read -r AZ1 AZ2 _ <<< "$(aws ec2 describe-availability-zones --filters Name=state,Values=available --query 'AvailabilityZones[0:2].ZoneName' --output text)"
SUFFIX=$((1000 + RANDOM % 9000))
TMP_DIR="/tmp/bdu-de01-${SUFFIX}"
mkdir -p "$TMP_DIR"
aws s3 cp "s3://${SRC_BUCKET}/source.zip" "$TMP_DIR/source.zip" >/dev/null || { echo "LOI: Khong thay s3://${SRC_BUCKET}/source.zip!"; exit 1; }
sudo dnf install -y unzip >/dev/null 2>&1 || true
mkdir -p "$TMP_DIR/src" && unzip -oq "$TMP_DIR/source.zip" -d "$TMP_DIR/src"
INIT_DETECT=$(find "$TMP_DIR/src" -maxdepth 3 -name '*.sql' | head -n 1)
if [ -n "$INIT_DETECT" ]; then
  DET_DB=$(grep -iE 'CREATE[[:space:]]+DATABASE|USE[[:space:]]+' "$INIT_DETECT" | head -n 1 | sed -E 's/.*(DATABASE([[:space:]]+IF[[:space:]]+NOT[[:space:]]+EXISTS)?|USE)[[:space:]]+`?([A-Za-z0-9_]+)`?.*/\3/I')
  [ -n "$DET_DB" ] && DB_NAME="$DET_DB"
fi
echo "Detected DB_NAME: $DB_NAME"
echo "Account: $ACCOUNT_ID | Region: $REGION | AZs: $AZ1, $AZ2 | Bucket: $SRC_BUCKET"

echo "=== [2/9] Tao VPC Chinh (10.0.0.0/16), Subnets, IGW, NAT, Route Tables ==="
VPC_ID=$(aws ec2 create-vpc --cidr-block 10.0.0.0/16 --query Vpc.VpcId --output text)
aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-support Value=true
aws ec2 modify-vpc-attribute --vpc-id "$VPC_ID" --enable-dns-hostnames Value=true
aws ec2 create-tags --resources "$VPC_ID" --tags Key=Name,Value="${PROJECT}-vpc-main"

mk_sub() {
  local s
  s=$(aws ec2 create-subnet --vpc-id "$1" --cidr-block "$2" --availability-zone "$3" --query Subnet.SubnetId --output text)
  aws ec2 create-tags --resources "$s" --tags Key=Name,Value="$4"
  if [ "${5:-0}" = "1" ]; then aws ec2 modify-subnet-attribute --subnet-id "$s" --map-public-ip-on-launch; fi
  echo "$s"
}
SUB_PUB1=$(mk_sub "$VPC_ID" 10.0.1.0/24  "$AZ1" "${PROJECT}-pub-1" 1)
SUB_PUB2=$(mk_sub "$VPC_ID" 10.0.2.0/24  "$AZ2" "${PROJECT}-pub-2" 1)
SUB_FE1=$(mk_sub  "$VPC_ID" 10.0.11.0/24 "$AZ1" "${PROJECT}-fe-1"  0)
SUB_FE2=$(mk_sub  "$VPC_ID" 10.0.12.0/24 "$AZ2" "${PROJECT}-fe-2"  0)
SUB_BE1=$(mk_sub  "$VPC_ID" 10.0.21.0/24 "$AZ1" "${PROJECT}-be-1"  0)
SUB_BE2=$(mk_sub  "$VPC_ID" 10.0.22.0/24 "$AZ2" "${PROJECT}-be-2"  0)
SUB_DB1=$(mk_sub  "$VPC_ID" 10.0.31.0/24 "$AZ1" "${PROJECT}-db-1"  0)
SUB_DB2=$(mk_sub  "$VPC_ID" 10.0.32.0/24 "$AZ2" "${PROJECT}-db-2"  0)

IGW_ID=$(aws ec2 create-internet-gateway --query InternetGateway.InternetGatewayId --output text)
aws ec2 attach-internet-gateway --vpc-id "$VPC_ID" --internet-gateway-id "$IGW_ID"
EIP_ALLOC=$(aws ec2 allocate-address --domain vpc --query AllocationId --output text)
NAT_ID=$(aws ec2 create-nat-gateway --subnet-id "$SUB_PUB1" --allocation-id "$EIP_ALLOC" --query NatGateway.NatGatewayId --output text)

RT_PUB=$(aws ec2 create-route-table --vpc-id "$VPC_ID" --query RouteTable.RouteTableId --output text)
aws ec2 create-route --route-table-id "$RT_PUB" --destination-cidr-block 0.0.0.0/0 --gateway-id "$IGW_ID" >/dev/null
aws ec2 associate-route-table --route-table-id "$RT_PUB" --subnet-id "$SUB_PUB1" >/dev/null
aws ec2 associate-route-table --route-table-id "$RT_PUB" --subnet-id "$SUB_PUB2" >/dev/null

RT_PRIV=$(aws ec2 create-route-table --vpc-id "$VPC_ID" --query RouteTable.RouteTableId --output text)
for s in "$SUB_FE1" "$SUB_FE2" "$SUB_BE1" "$SUB_BE2" "$SUB_DB1" "$SUB_DB2"; do
  aws ec2 associate-route-table --route-table-id "$RT_PRIV" --subnet-id "$s" >/dev/null
done
echo "Doi NAT Gateway available..."
aws ec2 wait nat-gateway-available --nat-gateway-ids "$NAT_ID"
aws ec2 create-route --route-table-id "$RT_PRIV" --destination-cidr-block 0.0.0.0/0 --nat-gateway-id "$NAT_ID" >/dev/null

echo "=== [3/9] Tao Security Groups, RDS MySQL, IAM ==="
mk_sg() {
  local g
  g=$(aws ec2 create-security-group --group-name "$2" --description "$3" --vpc-id "$1" --query GroupId --output text)
  aws ec2 create-tags --resources "$g" --tags Key=Name,Value="$2"
  echo "$g"
}
SG_ALB_PUB=$(mk_sg "$VPC_ID" "${PROJECT}-sg-alb-pub-${SUFFIX}" "Public ALB")
SG_FE=$(mk_sg      "$VPC_ID" "${PROJECT}-sg-fe-${SUFFIX}"      "Frontend")
SG_ALB_INT=$(mk_sg "$VPC_ID" "${PROJECT}-sg-alb-int-${SUFFIX}" "Internal ALB")
SG_BE=$(mk_sg      "$VPC_ID" "${PROJECT}-sg-be-${SUFFIX}"      "Backend")
SG_RDS=$(mk_sg     "$VPC_ID" "${PROJECT}-sg-rds-${SUFFIX}"     "RDS MySQL")

aws ec2 authorize-security-group-ingress --group-id "$SG_ALB_PUB" --protocol tcp --port 80   --cidr 0.0.0.0/0 >/dev/null
aws ec2 authorize-security-group-ingress --group-id "$SG_FE"      --protocol tcp --port 80   --source-group "$SG_ALB_PUB" >/dev/null
aws ec2 authorize-security-group-ingress --group-id "$SG_ALB_INT" --protocol tcp --port 8000 --source-group "$SG_FE" >/dev/null
aws ec2 authorize-security-group-ingress --group-id "$SG_BE"      --protocol tcp --port 8000 --source-group "$SG_ALB_INT" >/dev/null
aws ec2 authorize-security-group-ingress --group-id "$SG_RDS"     --protocol tcp --port 3306 --source-group "$SG_BE" >/dev/null

DB_SUBGRP="${PROJECT}-db-subgrp-${SUFFIX}"
DB_ID="${PROJECT}-mysql-${SUFFIX}"
aws rds create-db-subnet-group --db-subnet-group-name "$DB_SUBGRP" --db-subnet-group-description "Private DB" --subnet-ids "$SUB_DB1" "$SUB_DB2" >/dev/null
aws rds create-db-instance --db-instance-identifier "$DB_ID" --db-instance-class db.t3.micro --engine mysql \
  --master-username "$DB_USER" --master-user-password "$DB_PASS" --allocated-storage 20 \
  --vpc-security-group-ids "$SG_RDS" --db-subnet-group-name "$DB_SUBGRP" --no-publicly-accessible --backup-retention-period 0 >/dev/null

if aws iam get-role --role-name LabRole >/dev/null 2>&1; then
  EC2_PROFILE="LabInstanceProfile"
else
  EC2_ROLE="${PROJECT}-ec2-role-${SUFFIX}"
  EC2_PROFILE="${PROJECT}-ec2-profile-${SUFFIX}"
  cat > "$TMP_DIR/trust.json" <<'EOF'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}
EOF
  aws iam create-role --role-name "$EC2_ROLE" --assume-role-policy-document "file://${TMP_DIR}/trust.json" >/dev/null
  aws iam attach-role-policy --role-name "$EC2_ROLE" --policy-arn arn:aws:iam::aws:policy/AmazonS3FullAccess
  aws iam attach-role-policy --role-name "$EC2_ROLE" --policy-arn arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore
  aws iam create-instance-profile --instance-profile-name "$EC2_PROFILE" >/dev/null
  aws iam add-role-to-instance-profile --instance-profile-name "$EC2_PROFILE" --role-name "$EC2_ROLE"
  sleep 15
fi

echo "=== [4/9] Tao Public ALB & Internal ALB ==="
read -r ALB_PUB_ARN ALB_PUB_DNS ALB_PUB_ZONE <<< "$(aws elbv2 create-load-balancer --name "${PROJECT}-alb-pub-${SUFFIX}" --subnets "$SUB_PUB1" "$SUB_PUB2" --security-groups "$SG_ALB_PUB" --scheme internet-facing --type application --query 'LoadBalancers[0].[LoadBalancerArn,DNSName,CanonicalHostedZoneId]' --output text)"
TG_FE_ARN=$(aws elbv2 create-target-group --name "${PROJECT}-tg-fe-${SUFFIX}" --protocol HTTP --port 80 --vpc-id "$VPC_ID" --target-type instance --health-check-path / --health-check-interval-seconds 15 --healthy-threshold-count 2 --unhealthy-threshold-count 3 --query TargetGroups[0].TargetGroupArn --output text)
aws elbv2 create-listener --load-balancer-arn "$ALB_PUB_ARN" --protocol HTTP --port 80 --default-actions "Type=forward,TargetGroupArn=${TG_FE_ARN}" >/dev/null

read -r ALB_INT_ARN ALB_INT_DNS <<< "$(aws elbv2 create-load-balancer --name "${PROJECT}-alb-int-${SUFFIX}" --subnets "$SUB_BE1" "$SUB_BE2" --security-groups "$SG_ALB_INT" --scheme internal --type application --query 'LoadBalancers[0].[LoadBalancerArn,DNSName]' --output text)"
TG_BE_ARN=$(aws elbv2 create-target-group --name "${PROJECT}-tg-be-${SUFFIX}" --protocol HTTP --port 8000 --vpc-id "$VPC_ID" --target-type instance --health-check-path /api/health --health-check-interval-seconds 15 --healthy-threshold-count 2 --unhealthy-threshold-count 3 --query TargetGroups[0].TargetGroupArn --output text)
aws elbv2 create-listener --load-balancer-arn "$ALB_INT_ARN" --protocol HTTP --port 8000 --default-actions "Type=forward,TargetGroupArn=${TG_BE_ARN}" >/dev/null

echo "=== [5/9] Doi RDS available (4-6 phut)... ==="
aws rds wait db-instance-available --db-instance-identifier "$DB_ID"
DB_HOST=$(aws rds describe-db-instances --db-instance-identifier "$DB_ID" --query DBInstances[0].Endpoint.Address --output text)
echo "RDS Endpoint: $DB_HOST"

echo "=== [6/9] Tao Launch Templates & Auto Scaling Groups ==="
AMI_ID=$(aws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 --query Parameter.Value --output text)
KEY_NAME="${PROJECT}-key-${SUFFIX}"
aws ec2 create-key-pair --key-name "$KEY_NAME" --query KeyMaterial --output text > "$TMP_DIR/bdu-key.pem"
chmod 400 "$TMP_DIR/bdu-key.pem"
aws s3 cp "$TMP_DIR/bdu-key.pem" "s3://${SRC_BUCKET}/bdu-key.pem" >/dev/null

cat > "$TMP_DIR/ud-be.sh" <<EOF
#!/bin/bash
set -euxo pipefail
dnf install -y python3-pip unzip
mkdir -p /opt/app
aws s3 cp s3://${SRC_BUCKET}/source.zip /tmp/source.zip --region ${REGION}
unzip -o /tmp/source.zip -d /opt/app
BE_DIR=\$(find /opt/app -maxdepth 2 -name main.py -printf '%h\n' | head -n 1)
INIT_SQL=\$(find /opt/app -maxdepth 3 -name init.sql | head -n 1)
pip3 install --no-cache-dir -r "\${BE_DIR}/requirements.txt"

python3 - <<'PYEOF'
import os, time, pymysql
for _ in range(20):
    try:
        conn = pymysql.connect(host="${DB_HOST}", port=3306, user="${DB_USER}", password="${DB_PASS}", charset="utf8mb4", autocommit=True)
        break
    except Exception:
        time.sleep(3)
cur = conn.cursor()
cur.execute("CREATE DATABASE IF NOT EXISTS \`${DB_NAME}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci")
cur.execute("USE \`${DB_NAME}\`")
sql_file = "\${INIT_SQL}"
if sql_file and os.path.exists(sql_file):
    cur.execute("SHOW TABLES LIKE 'todos'")
    has_tbl = cur.fetchone() is not None
    need = True
    if has_tbl:
        cur.execute("SELECT COUNT(*) FROM todos")
        if cur.fetchone()[0] > 0: need = False
    if need:
        for stmt in open(sql_file, encoding="utf-8").read().split(";"):
            if stmt.strip():
                try: cur.execute(stmt.strip())
                except Exception: pass
conn.close()
PYEOF

cat > "\${BE_DIR}/.env" <<'ENVEOF'
DB_HOST=${DB_HOST}
DB_PORT=3306
DB_NAME=${DB_NAME}
DB_USER=${DB_USER}
DB_PASSWORD=${DB_PASS}
S3_BUCKET=${SRC_BUCKET}
S3_PREFIX=anh/
AWS_REGION=${REGION}
S3_ENDPOINT_URL=https://s3.${REGION}.amazonaws.com
ENVEOF

cat > /etc/systemd/system/bdu-backend.service <<SVCEOF
[Unit]
Description=BDU Backend FastAPI
After=network.target
[Service]
WorkingDirectory=\${BE_DIR}
EnvironmentFile=\${BE_DIR}/.env
ExecStart=/usr/bin/python3 -m uvicorn main:app --host 0.0.0.0 --port 8000
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
SVCEOF
systemctl daemon-reload
systemctl enable --now bdu-backend
EOF

cat > "$TMP_DIR/ud-fe.sh" <<EOF
#!/bin/bash
set -euxo pipefail
dnf install -y nginx unzip
mkdir -p /opt/app
aws s3 cp s3://${SRC_BUCKET}/source.zip /tmp/source.zip --region ${REGION}
unzip -o /tmp/source.zip -d /opt/app
FE_DIR=\$(find /opt/app -maxdepth 2 -name index.html -printf '%h\n' | head -n 1)
rm -rf /usr/share/nginx/html/*
cp -r "\${FE_DIR}"/* /usr/share/nginx/html/

cat > /etc/nginx/nginx.conf <<'NGXEOF'
user nginx;
worker_processes auto;
error_log /var/log/nginx/error.log notice;
pid /run/nginx.pid;
events { worker_connections 1024; }
http {
    include /etc/nginx/mime.types;
    default_type application/octet-stream;
    sendfile on;
    keepalive_timeout 65;
    server {
        listen 80 default_server;
        server_name _;
        root /usr/share/nginx/html;
        index index.html;
        resolver 169.254.169.253 valid=10s;
        set \$backend_upstream http://${ALB_INT_DNS}:8000;
        client_max_body_size 6m;
        location /api/ {
            proxy_pass \$backend_upstream;
            proxy_set_header Host \$host;
            proxy_set_header X-Real-IP \$remote_addr;
            proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        }
        location / { try_files \$uri \$uri/ /index.html; }
    }
}
NGXEOF
systemctl enable --now nginx
EOF

UD_BE_B64=$(base64 -w 0 "$TMP_DIR/ud-be.sh")
UD_FE_B64=$(base64 -w 0 "$TMP_DIR/ud-fe.sh")

cat > "$TMP_DIR/lt-be.json" <<EOF
{"ImageId":"${AMI_ID}","InstanceType":"t3.micro","KeyName":"${KEY_NAME}","IamInstanceProfile":{"Name":"${EC2_PROFILE}"},"SecurityGroupIds":["${SG_BE}"],"UserData":"${UD_BE_B64}","TagSpecifications":[{"ResourceType":"instance","Tags":[{"Key":"Name","Value":"${PROJECT}-backend-ec2"}]}]}
EOF
cat > "$TMP_DIR/lt-fe.json" <<EOF
{"ImageId":"${AMI_ID}","InstanceType":"t3.micro","KeyName":"${KEY_NAME}","IamInstanceProfile":{"Name":"${EC2_PROFILE}"},"SecurityGroupIds":["${SG_FE}"],"UserData":"${UD_FE_B64}","TagSpecifications":[{"ResourceType":"instance","Tags":[{"Key":"Name","Value":"${PROJECT}-frontend-ec2"}]}]}
EOF

LT_BE_ID=$(aws ec2 create-launch-template --launch-template-name "${PROJECT}-lt-be-${SUFFIX}" --launch-template-data "file://${TMP_DIR}/lt-be.json" --query LaunchTemplate.LaunchTemplateId --output text)
LT_FE_ID=$(aws ec2 create-launch-template --launch-template-name "${PROJECT}-lt-fe-${SUFFIX}" --launch-template-data "file://${TMP_DIR}/lt-fe.json" --query LaunchTemplate.LaunchTemplateId --output text)

ASG_BE="${PROJECT}-asg-be-${SUFFIX}"
ASG_FE="${PROJECT}-asg-fe-${SUFFIX}"
aws autoscaling create-auto-scaling-group --auto-scaling-group-name "$ASG_BE" --launch-template "LaunchTemplateId=${LT_BE_ID},Version=\$Latest" --min-size 2 --desired-capacity 2 --max-size 4 --vpc-zone-identifier "${SUB_BE1},${SUB_BE2}" --target-group-arns "$TG_BE_ARN" --health-check-type ELB --health-check-grace-period 300
aws autoscaling create-auto-scaling-group --auto-scaling-group-name "$ASG_FE" --launch-template "LaunchTemplateId=${LT_FE_ID},Version=\$Latest" --min-size 2 --desired-capacity 2 --max-size 4 --vpc-zone-identifier "${SUB_FE1},${SUB_FE2}" --target-group-arns "$TG_FE_ARN" --health-check-type ELB --health-check-grace-period 300

cat > "$TMP_DIR/cpu-pol.json" <<'EOF'
{"PredefinedMetricSpecification":{"PredefinedMetricType":"ASGAverageCPUUtilization"},"TargetValue":50.0}
EOF
aws autoscaling put-scaling-policy --auto-scaling-group-name "$ASG_BE" --policy-name cpu-target-50 --policy-type TargetTrackingScaling --target-tracking-configuration "file://${TMP_DIR}/cpu-pol.json" >/dev/null
aws autoscaling put-scaling-policy --auto-scaling-group-name "$ASG_FE" --policy-name cpu-target-50 --policy-type TargetTrackingScaling --target-tracking-configuration "file://${TMP_DIR}/cpu-pol.json" >/dev/null

echo "=== [7/9] Tao Route 53 Hosted Zone + Alias ==="
read -r HZ_ID NS1 <<< "$(aws route53 create-hosted-zone --name "$DOMAIN" --caller-reference "${PROJECT}-${SUFFIX}-$(date +%s)" --query '[HostedZone.Id,DelegationSet.NameServers[0]]' --output text)"
HZ_ID="${HZ_ID#/hostedzone/}"
cat > "$TMP_DIR/r53.json" <<EOF
{"Changes":[{"Action":"UPSERT","ResourceRecordSet":{"Name":"${DOMAIN}","Type":"A","AliasTarget":{"HostedZoneId":"${ALB_PUB_ZONE}","DNSName":"${ALB_PUB_DNS}","EvaluateTargetHealth":true}}}]}
EOF
aws route53 change-resource-record-sets --hosted-zone-id "$HZ_ID" --change-batch "file://${TMP_DIR}/r53.json" >/dev/null

echo "=== [8/9] Tao CloudWatch Alarms ==="
ALB_FULL="${ALB_PUB_ARN#*loadbalancer/}"
TG_FULL="${TG_FE_ARN#*:targetgroup/}"
aws cloudwatch put-metric-alarm --alarm-name "${PROJECT}-fe-high-cpu-${SUFFIX}" --namespace AWS/EC2 --metric-name CPUUtilization --dimensions "Name=AutoScalingGroupName,Value=${ASG_FE}" --statistic Average --period 60 --evaluation-periods 2 --threshold 70 --comparison-operator GreaterThanThreshold
aws cloudwatch put-metric-alarm --alarm-name "${PROJECT}-be-high-cpu-${SUFFIX}" --namespace AWS/EC2 --metric-name CPUUtilization --dimensions "Name=AutoScalingGroupName,Value=${ASG_BE}" --statistic Average --period 60 --evaluation-periods 2 --threshold 70 --comparison-operator GreaterThanThreshold
aws cloudwatch put-metric-alarm --alarm-name "${PROJECT}-alb-unhealthy-${SUFFIX}" --namespace AWS/ApplicationELB --metric-name UnHealthyHostCount --dimensions "Name=TargetGroup,Value=targetgroup/${TG_FULL}" "Name=LoadBalancer,Value=${ALB_FULL}" --statistic Average --period 60 --evaluation-periods 1 --threshold 0 --comparison-operator GreaterThanThreshold

echo "=== [9/9] CAU 2: 2 VPC chi nhanh (Ca Mau & Dong Nam) + VPC Peering ==="
mk_branch() {
  local short="$1" vcidr="$2" scidr="$3"
  local v sub igw rt sg ec2 pcx
  v=$(aws ec2 create-vpc --cidr-block "$vcidr" --query Vpc.VpcId --output text)
  aws ec2 modify-vpc-attribute --vpc-id "$v" --enable-dns-support Value=true
  aws ec2 modify-vpc-attribute --vpc-id "$v" --enable-dns-hostnames Value=true
  aws ec2 create-tags --resources "$v" --tags Key=Name,Value="${PROJECT}-vpc-${short}"
  sub=$(mk_sub "$v" "$scidr" "$AZ1" "${PROJECT}-sub-${short}" 1)
  igw=$(aws ec2 create-internet-gateway --query InternetGateway.InternetGatewayId --output text)
  aws ec2 attach-internet-gateway --vpc-id "$v" --internet-gateway-id "$igw"
  rt=$(aws ec2 create-route-table --vpc-id "$v" --query RouteTable.RouteTableId --output text)
  aws ec2 create-route --route-table-id "$rt" --destination-cidr-block 0.0.0.0/0 --gateway-id "$igw" >/dev/null
  aws ec2 associate-route-table --route-table-id "$rt" --subnet-id "$sub" >/dev/null
  sg=$(mk_sg "$v" "${PROJECT}-sg-${short}-${SUFFIX}" "Branch ${short}")
  aws ec2 authorize-security-group-ingress --group-id "$sg" --protocol tcp --port 22 --cidr 0.0.0.0/0 >/dev/null
  ec2=$(aws ec2 run-instances --image-id "$AMI_ID" --instance-type t3.micro --key-name "$KEY_NAME" --subnet-id "$sub" --security-group-ids "$sg" --iam-instance-profile "Name=${EC2_PROFILE}" --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${PROJECT}-ec2-${short}}]" --query Instances[0].InstanceId --output text)
  pcx=$(aws ec2 create-vpc-peering-connection --vpc-id "$v" --peer-vpc-id "$VPC_ID" --query VpcPeeringConnection.VpcPeeringConnectionId --output text)
  aws ec2 accept-vpc-peering-connection --vpc-peering-connection-id "$pcx" >/dev/null
  aws ec2 create-tags --resources "$pcx" --tags Key=Name,Value="${PROJECT}-pcx-${short}-to-main"
  aws ec2 create-route --route-table-id "$rt" --destination-cidr-block 10.0.0.0/16 --vpc-peering-connection-id "$pcx" >/dev/null
  aws ec2 create-route --route-table-id "$RT_PRIV" --destination-cidr-block "$vcidr" --vpc-peering-connection-id "$pcx" >/dev/null
  aws ec2 authorize-security-group-ingress --group-id "$SG_FE" --protocol tcp --port 80 --cidr "$vcidr" >/dev/null
  aws ec2 authorize-security-group-ingress --group-id "$SG_FE" --protocol tcp --port 22 --cidr "$vcidr" >/dev/null
  aws ec2 authorize-security-group-ingress --group-id "$SG_BE" --protocol tcp --port 22 --cidr "$vcidr" >/dev/null
  echo "${ec2} ${pcx}"
}
read -r EC2_CM PCX_CM <<< "$(mk_branch camau   10.1.0.0/16 10.1.1.0/24)"
read -r EC2_DN PCX_DN <<< "$(mk_branch dongnam 10.2.0.0/16 10.2.1.0/24)"

sleep 20
FE_IP=$(aws ec2 describe-instances --filters "Name=vpc-id,Values=${VPC_ID}" "Name=tag:Name,Values=${PROJECT}-frontend-ec2" "Name=instance-state-name,Values=pending,running" --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text)
BE_IP=$(aws ec2 describe-instances --filters "Name=vpc-id,Values=${VPC_ID}" "Name=tag:Name,Values=${PROJECT}-backend-ec2" "Name=instance-state-name,Values=pending,running" --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text)
CM_PUB=$(aws ec2 describe-instances --instance-ids "$EC2_CM" --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
DN_PUB=$(aws ec2 describe-instances --instance-ids "$EC2_DN" --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)

echo ""
echo "============================================================"
echo " HOAN THANH TOAN BO DE 01 (CAU 1 + CAU 2)!"
echo "============================================================"
echo "Public ALB URL   : http://${ALB_PUB_DNS}"
echo "Route 53         : nslookup ${DOMAIN} ${NS1}"
echo "Frontend Priv IP : ${FE_IP}"
echo "EC2 Ca Mau       : ${EC2_CM} | Peering: ${PCX_CM}"
echo "EC2 Dong Nam     : ${EC2_DN} | Peering: ${PCX_DN}"
echo "Key SSH (.pem)   : tai bdu-key.pem tu S3 bucket ${SRC_BUCKET}"
echo "SSH Ca Mau (PS)  : ssh -i bdu-key.pem ec2-user@${CM_PUB}"
echo "SSH Dong Nam (PS): ssh -i bdu-key.pem ec2-user@${DN_PUB}"
echo "SSH Backend (PS) : ssh -i bdu-key.pem -J ec2-user@${CM_PUB} ec2-user@${BE_IP}"
echo "SSH Frontend (PS): ssh -i bdu-key.pem -J ec2-user@${CM_PUB} ec2-user@${FE_IP}"
echo ""
echo "Lenh dan vao EC2 Ca Mau & EC2 Dong Nam (EC2 Instance Connect) de chup 2.3 & 2.4:"
echo "hostname && hostname -I && curl -i http://${FE_IP}/ | head -n 15 && curl -s http://${FE_IP}/api/todos ; echo ''"
MAIN_SCRIPT
