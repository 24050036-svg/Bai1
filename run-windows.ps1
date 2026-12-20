# ==============================================================================
# DE 01 (EC2 3-TIER) + CAU 2 (CA MAU & DONG NAM) — BAN DAN TRUC TIEP (ALL-IN-ONE)
# KHONG CAN COPY FILE HAY THU MUC!
# Cach dung:
#   1. Mo PowerShell, cd vao thu muc ma nguon (co backend/, frontend/, db/)
#   2. Chay `aws configure` de dang nhap tai khoan AWS thi
#   3. Ctrl+A -> Ctrl+C toan bo file nay -> dan thang vao PowerShell -> Enter
# ==============================================================================
& {
$Region     = "ap-southeast-1"
$Project    = "bdu-tuyensinh"
$DbName     = "todo_db"
$DbUser     = "todo_user"
$DbPass     = "BduPass12345!"
$DomainName = "tuyensinh.bdu-exam.vn"
$SourceDir  = (Get-Location).Path

$ErrorActionPreference = "Stop"
$env:AWS_DEFAULT_REGION = $Region
$env:AWS_PAGER = ""

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    [System.IO.File]::WriteAllText($Path, $Text, [System.Text.UTF8Encoding]::new($false))
}
function Invoke-Aws([string[]]$AwsArgs) {
    $out = & aws @AwsArgs 2>&1
    if ($LASTEXITCODE -ne 0) { throw "AWS CLI loi ($LASTEXITCODE): aws $($AwsArgs -join ' ')`n$out" }
    return ($out -join "`n").Trim()
}
function To-Base64Linux([string]$Text) {
    return [Convert]::ToBase64String([System.Text.UTF8Encoding]::new($false).GetBytes(($Text -replace "`r`n","`n")))
}

Write-Host "=== [1/9] Kiem tra tai khoan AWS ===" -ForegroundColor Cyan
$AccountId = Invoke-Aws @("sts","get-caller-identity","--query","Account","--output","text")
$AzList    = (Invoke-Aws @("ec2","describe-availability-zones","--filters","Name=state,Values=available","--query","AvailabilityZones[0:2].ZoneName","--output","text")) -split "\s+"
$Az1 = $AzList[0]; $Az2 = $AzList[1]
$Suffix     = Get-Random -Minimum 1000 -Maximum 9999
$BucketName = "$Project-$AccountId-$Suffix".ToLower()
$TmpDir     = Join-Path $env:TEMP "bdu-de01-$Suffix"
New-Item -ItemType Directory -Force -Path $TmpDir | Out-Null
Write-Host "Account: $AccountId | Region: $Region | AZs: $Az1, $Az2 | Bucket: $BucketName"

Write-Host "=== [2/9] Tao VPC Chinh (10.0.0.0/16), Subnets, IGW, NAT, Route Tables ===" -ForegroundColor Cyan
$VpcId = Invoke-Aws @("ec2","create-vpc","--cidr-block","10.0.0.0/16","--query","Vpc.VpcId","--output","text")
Invoke-Aws @("ec2","modify-vpc-attribute","--vpc-id",$VpcId,"--enable-dns-support","Value=true") | Out-Null
Invoke-Aws @("ec2","modify-vpc-attribute","--vpc-id",$VpcId,"--enable-dns-hostnames","Value=true") | Out-Null
Invoke-Aws @("ec2","create-tags","--resources",$VpcId,"--tags","Key=Name,Value=$Project-vpc-main") | Out-Null

function New-Sub([string]$V,[string]$C,[string]$A,[string]$N,[bool]$Pub=$false) {
    $sid = Invoke-Aws @("ec2","create-subnet","--vpc-id",$V,"--cidr-block",$C,"--availability-zone",$A,"--query","Subnet.SubnetId","--output","text")
    Invoke-Aws @("ec2","create-tags","--resources",$sid,"--tags","Key=Name,Value=$N") | Out-Null
    if ($Pub) { Invoke-Aws @("ec2","modify-subnet-attribute","--subnet-id",$sid,"--map-public-ip-on-launch") | Out-Null }
    return $sid
}
$SubPub1 = New-Sub $VpcId "10.0.1.0/24"  $Az1 "$Project-pub-1" $true
$SubPub2 = New-Sub $VpcId "10.0.2.0/24"  $Az2 "$Project-pub-2" $true
$SubFe1  = New-Sub $VpcId "10.0.11.0/24" $Az1 "$Project-fe-1"  $false
$SubFe2  = New-Sub $VpcId "10.0.12.0/24" $Az2 "$Project-fe-2"  $false
$SubBe1  = New-Sub $VpcId "10.0.21.0/24" $Az1 "$Project-be-1"  $false
$SubBe2  = New-Sub $VpcId "10.0.22.0/24" $Az2 "$Project-be-2"  $false
$SubDb1  = New-Sub $VpcId "10.0.31.0/24" $Az1 "$Project-db-1"  $false
$SubDb2  = New-Sub $VpcId "10.0.32.0/24" $Az2 "$Project-db-2"  $false

$IgwId = Invoke-Aws @("ec2","create-internet-gateway","--query","InternetGateway.InternetGatewayId","--output","text")
Invoke-Aws @("ec2","attach-internet-gateway","--vpc-id",$VpcId,"--internet-gateway-id",$IgwId) | Out-Null
$EipAlloc = Invoke-Aws @("ec2","allocate-address","--domain","vpc","--query","AllocationId","--output","text")
$NatId    = Invoke-Aws @("ec2","create-nat-gateway","--subnet-id",$SubPub1,"--allocation-id",$EipAlloc,"--query","NatGateway.NatGatewayId","--output","text")

$RtPub = Invoke-Aws @("ec2","create-route-table","--vpc-id",$VpcId,"--query","RouteTable.RouteTableId","--output","text")
Invoke-Aws @("ec2","create-route","--route-table-id",$RtPub,"--destination-cidr-block","0.0.0.0/0","--gateway-id",$IgwId) | Out-Null
Invoke-Aws @("ec2","associate-route-table","--route-table-id",$RtPub,"--subnet-id",$SubPub1) | Out-Null
Invoke-Aws @("ec2","associate-route-table","--route-table-id",$RtPub,"--subnet-id",$SubPub2) | Out-Null

$RtPriv = Invoke-Aws @("ec2","create-route-table","--vpc-id",$VpcId,"--query","RouteTable.RouteTableId","--output","text")
foreach ($s in @($SubFe1,$SubFe2,$SubBe1,$SubBe2,$SubDb1,$SubDb2)) {
    Invoke-Aws @("ec2","associate-route-table","--route-table-id",$RtPriv,"--subnet-id",$s) | Out-Null
}
Write-Host "Doi NAT Gateway available..." -ForegroundColor Yellow
Invoke-Aws @("ec2","wait","nat-gateway-available","--nat-gateway-ids",$NatId) | Out-Null
Invoke-Aws @("ec2","create-route","--route-table-id",$RtPriv,"--destination-cidr-block","0.0.0.0/0","--nat-gateway-id",$NatId) | Out-Null

Write-Host "=== [3/9] Tao Security Groups, S3, RDS MySQL, IAM ===" -ForegroundColor Cyan
function New-Sg([string]$V,[string]$N,[string]$D) {
    $sg = Invoke-Aws @("ec2","create-security-group","--group-name",$N,"--description",$D,"--vpc-id",$V,"--query","GroupId","--output","text")
    Invoke-Aws @("ec2","create-tags","--resources",$sg,"--tags","Key=Name,Value=$N") | Out-Null
    return $sg
}
$SgAlbPub = New-Sg $VpcId "$Project-sg-alb-pub-$Suffix" "Public ALB"
$SgFe     = New-Sg $VpcId "$Project-sg-fe-$Suffix"      "Frontend"
$SgAlbInt = New-Sg $VpcId "$Project-sg-alb-int-$Suffix" "Internal ALB"
$SgBe     = New-Sg $VpcId "$Project-sg-be-$Suffix"      "Backend"
$SgRds    = New-Sg $VpcId "$Project-sg-rds-$Suffix"     "RDS MySQL"

Invoke-Aws @("ec2","authorize-security-group-ingress","--group-id",$SgAlbPub,"--protocol","tcp","--port","80","--cidr","0.0.0.0/0") | Out-Null
Invoke-Aws @("ec2","authorize-security-group-ingress","--group-id",$SgFe,"--protocol","tcp","--port","80","--source-group",$SgAlbPub) | Out-Null
Invoke-Aws @("ec2","authorize-security-group-ingress","--group-id",$SgAlbInt,"--protocol","tcp","--port","8000","--source-group",$SgFe) | Out-Null
Invoke-Aws @("ec2","authorize-security-group-ingress","--group-id",$SgBe,"--protocol","tcp","--port","8000","--source-group",$SgAlbInt) | Out-Null
Invoke-Aws @("ec2","authorize-security-group-ingress","--group-id",$SgRds,"--protocol","tcp","--port","3306","--source-group",$SgBe) | Out-Null

# S3 + upload source.zip
if ($Region -eq "us-east-1") { Invoke-Aws @("s3api","create-bucket","--bucket",$BucketName) | Out-Null }
else { Invoke-Aws @("s3api","create-bucket","--bucket",$BucketName,"--create-bucket-configuration","LocationConstraint=$Region") | Out-Null }
$ItemsToZip = @("backend","frontend","db") | ForEach-Object { Join-Path $SourceDir $_ } | Where-Object { Test-Path $_ }
if ($ItemsToZip.Count -eq 0) { throw "Khong tim thay backend/frontend/db trong $SourceDir. Hay cd vao thu muc ma nguon!" }
Compress-Archive -Path $ItemsToZip -DestinationPath "$TmpDir\source.zip" -Force
Invoke-Aws @("s3","cp","$TmpDir\source.zip","s3://$BucketName/deploy/source.zip") | Out-Null

# RDS MySQL
$DbSubnetGroup = "$Project-db-subgrp-$Suffix"
$DbInstanceId  = "$Project-mysql-$Suffix"
Invoke-Aws @("rds","create-db-subnet-group","--db-subnet-group-name",$DbSubnetGroup,"--db-subnet-group-description","Private DB subnets","--subnet-ids",$SubDb1,$SubDb2) | Out-Null
Invoke-Aws @("rds","create-db-instance","--db-instance-identifier",$DbInstanceId,"--db-instance-class","db.t3.micro","--engine","mysql","--master-username",$DbUser,"--master-user-password",$DbPass,"--db-name",$DbName,"--allocated-storage","20","--vpc-security-group-ids",$SgRds,"--db-subnet-group-name",$DbSubnetGroup,"--no-publicly-accessible","--backup-retention-period","0") | Out-Null

# IAM Role (tu nhan AWS Academy LabRole hoac tao moi)
$null = & aws iam get-role --role-name LabRole 2>&1
if ($LASTEXITCODE -eq 0) {
    $Ec2ProfileName = "LabInstanceProfile"
} else {
    $Ec2RoleName    = "$Project-ec2-role-$Suffix"
    $Ec2ProfileName = "$Project-ec2-profile-$Suffix"
    Write-Utf8NoBom "$TmpDir\ec2-trust.json" '{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
    Invoke-Aws @("iam","create-role","--role-name",$Ec2RoleName,"--assume-role-policy-document","file://$TmpDir\ec2-trust.json") | Out-Null
    Invoke-Aws @("iam","attach-role-policy","--role-name",$Ec2RoleName,"--policy-arn","arn:aws:iam::aws:policy/AmazonS3FullAccess") | Out-Null
    Invoke-Aws @("iam","attach-role-policy","--role-name",$Ec2RoleName,"--policy-arn","arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore") | Out-Null
    Invoke-Aws @("iam","create-instance-profile","--instance-profile-name",$Ec2ProfileName) | Out-Null
    Invoke-Aws @("iam","add-role-to-instance-profile","--instance-profile-name",$Ec2ProfileName,"--role-name",$Ec2RoleName) | Out-Null
    Start-Sleep -Seconds 15
}

Write-Host "=== [4/9] Tao Public ALB & Internal ALB ===" -ForegroundColor Cyan
$AlbPubJson = Invoke-Aws @("elbv2","create-load-balancer","--name","$Project-alb-pub-$Suffix","--subnets",$SubPub1,$SubPub2,"--security-groups",$SgAlbPub,"--scheme","internet-facing","--type","application","--output","json") | ConvertFrom-Json
$AlbPubArn  = $AlbPubJson.LoadBalancers[0].LoadBalancerArn
$AlbPubDns  = $AlbPubJson.LoadBalancers[0].DNSName
$AlbPubZone = $AlbPubJson.LoadBalancers[0].CanonicalHostedZoneId
$TgFeArn    = Invoke-Aws @("elbv2","create-target-group","--name","$Project-tg-fe-$Suffix","--protocol","HTTP","--port","80","--vpc-id",$VpcId,"--target-type","instance","--health-check-path","/","--health-check-interval-seconds","15","--healthy-threshold-count","2","--unhealthy-threshold-count","3","--query","TargetGroups[0].TargetGroupArn","--output","text")
Invoke-Aws @("elbv2","create-listener","--load-balancer-arn",$AlbPubArn,"--protocol","HTTP","--port","80","--default-actions","Type=forward,TargetGroupArn=$TgFeArn") | Out-Null

$AlbIntJson = Invoke-Aws @("elbv2","create-load-balancer","--name","$Project-alb-int-$Suffix","--subnets",$SubBe1,$SubBe2,"--security-groups",$SgAlbInt,"--scheme","internal","--type","application","--output","json") | ConvertFrom-Json
$AlbIntDns  = $AlbIntJson.LoadBalancers[0].DNSName
$TgBeArn    = Invoke-Aws @("elbv2","create-target-group","--name","$Project-tg-be-$Suffix","--protocol","HTTP","--port","8000","--vpc-id",$VpcId,"--target-type","instance","--health-check-path","/api/health","--health-check-interval-seconds","15","--healthy-threshold-count","2","--unhealthy-threshold-count","3","--query","TargetGroups[0].TargetGroupArn","--output","text")
Invoke-Aws @("elbv2","create-listener","--load-balancer-arn",$AlbIntJson.LoadBalancers[0].LoadBalancerArn,"--protocol","HTTP","--port","8000","--default-actions","Type=forward,TargetGroupArn=$TgBeArn") | Out-Null

Write-Host "=== [5/9] Doi RDS available (4-6 phut)... ===" -ForegroundColor Yellow
Invoke-Aws @("rds","wait","db-instance-available","--db-instance-identifier",$DbInstanceId) | Out-Null
$DbHost = Invoke-Aws @("rds","describe-db-instances","--db-instance-identifier",$DbInstanceId,"--query","DBInstances[0].Endpoint.Address","--output","text")
Write-Host "RDS Endpoint: $DbHost" -ForegroundColor Green

Write-Host "=== [6/9] Tao Launch Templates & Auto Scaling Groups ===" -ForegroundColor Cyan
$AmiId = Invoke-Aws @("ssm","get-parameter","--name","/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64","--query","Parameter.Value","--output","text")

$BeUserData = @"
#!/bin/bash
set -euxo pipefail
dnf install -y python3-pip unzip
mkdir -p /opt/app
aws s3 cp s3://$BucketName/deploy/source.zip /tmp/source.zip --region $Region
unzip -o /tmp/source.zip -d /opt/app
pip3 install --no-cache-dir -r /opt/app/backend/requirements.txt

python3 - <<'PYEOF'
import os, time, pymysql
for i in range(20):
    try:
        conn = pymysql.connect(host="$DbHost", port=3306, user="$DbUser", password="$DbPass", charset="utf8mb4", autocommit=True)
        break
    except Exception:
        time.sleep(3)
cur = conn.cursor()
cur.execute("CREATE DATABASE IF NOT EXISTS ``$DbName`` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci")
cur.execute("USE ``$DbName``")
sql_file = "/opt/app/db/init.sql"
if os.path.exists(sql_file):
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

cat <<'ENVEOF' > /opt/app/backend/.env
DB_HOST=$DbHost
DB_PORT=3306
DB_NAME=$DbName
DB_USER=$DbUser
DB_PASSWORD=$DbPass
S3_BUCKET=$BucketName
S3_PREFIX=anh/
AWS_REGION=$Region
S3_ENDPOINT_URL=https://s3.$Region.amazonaws.com
ENVEOF

cat <<'SVCEOF' > /etc/systemd/system/bdu-backend.service
[Unit]
Description=BDU Backend FastAPI
After=network.target
[Service]
WorkingDirectory=/opt/app/backend
EnvironmentFile=/opt/app/backend/.env
ExecStart=/usr/bin/python3 -m uvicorn main:app --host 0.0.0.0 --port 8000
Restart=always
RestartSec=3
[Install]
WantedBy=multi-user.target
SVCEOF

systemctl daemon-reload
systemctl enable --now bdu-backend
"@

$FeUserData = @"
#!/bin/bash
set -euxo pipefail
dnf install -y nginx unzip
mkdir -p /opt/app
aws s3 cp s3://$BucketName/deploy/source.zip /tmp/source.zip --region $Region
unzip -o /tmp/source.zip -d /opt/app
rm -rf /usr/share/nginx/html/*
cp -r /opt/app/frontend/* /usr/share/nginx/html/

cat <<'NGXEOF' > /etc/nginx/nginx.conf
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
        set `$backend_upstream http://${AlbIntDns}:8000;
        client_max_body_size 6m;
        location /api/ {
            proxy_pass `$backend_upstream;
            proxy_set_header Host `$host;
            proxy_set_header X-Real-IP `$remote_addr;
            proxy_set_header X-Forwarded-For `$proxy_add_x_forwarded_for;
        }
        location / { try_files `$uri `$uri/ /index.html; }
    }
}
NGXEOF

systemctl enable --now nginx
"@

$LtBeObj = [ordered]@{ ImageId=$AmiId; InstanceType="t3.micro"; IamInstanceProfile=@{Name=$Ec2ProfileName}; SecurityGroupIds=@($SgBe); UserData=(To-Base64Linux $BeUserData); TagSpecifications=@(@{ResourceType="instance";Tags=@(@{Key="Name";Value="$Project-backend-ec2"})}) }
$LtFeObj = [ordered]@{ ImageId=$AmiId; InstanceType="t3.micro"; IamInstanceProfile=@{Name=$Ec2ProfileName}; SecurityGroupIds=@($SgFe); UserData=(To-Base64Linux $FeUserData); TagSpecifications=@(@{ResourceType="instance";Tags=@(@{Key="Name";Value="$Project-frontend-ec2"})}) }
Write-Utf8NoBom "$TmpDir\lt-be.json" ($LtBeObj | ConvertTo-Json -Depth 6)
Write-Utf8NoBom "$TmpDir\lt-fe.json" ($LtFeObj | ConvertTo-Json -Depth 6)

$LtBeId = Invoke-Aws @("ec2","create-launch-template","--launch-template-name","$Project-lt-be-$Suffix","--launch-template-data","file://$TmpDir\lt-be.json","--query","LaunchTemplate.LaunchTemplateId","--output","text")
$LtFeId = Invoke-Aws @("ec2","create-launch-template","--launch-template-name","$Project-lt-fe-$Suffix","--launch-template-data","file://$TmpDir\lt-fe.json","--query","LaunchTemplate.LaunchTemplateId","--output","text")

$AsgBeName = "$Project-asg-be-$Suffix"
$AsgFeName = "$Project-asg-fe-$Suffix"
Invoke-Aws @("autoscaling","create-auto-scaling-group","--auto-scaling-group-name",$AsgBeName,"--launch-template","LaunchTemplateId=$LtBeId,Version=`$Latest","--min-size","2","--desired-capacity","2","--max-size","4","--vpc-zone-identifier","$SubBe1,$SubBe2","--target-group-arns",$TgBeArn,"--health-check-type","ELB","--health-check-grace-period","300") | Out-Null
Invoke-Aws @("autoscaling","create-auto-scaling-group","--auto-scaling-group-name",$AsgFeName,"--launch-template","LaunchTemplateId=$LtFeId,Version=`$Latest","--min-size","2","--desired-capacity","2","--max-size","4","--vpc-zone-identifier","$SubFe1,$SubFe2","--target-group-arns",$TgFeArn,"--health-check-type","ELB","--health-check-grace-period","300") | Out-Null

Write-Utf8NoBom "$TmpDir\cpu-pol.json" '{"PredefinedMetricSpecification":{"PredefinedMetricType":"ASGAverageCPUUtilization"},"TargetValue":50.0}'
Invoke-Aws @("autoscaling","put-scaling-policy","--auto-scaling-group-name",$AsgBeName,"--policy-name","cpu-target-50","--policy-type","TargetTrackingScaling","--target-tracking-configuration","file://$TmpDir\cpu-pol.json") | Out-Null
Invoke-Aws @("autoscaling","put-scaling-policy","--auto-scaling-group-name",$AsgFeName,"--policy-name","cpu-target-50","--policy-type","TargetTrackingScaling","--target-tracking-configuration","file://$TmpDir\cpu-pol.json") | Out-Null

Write-Host "=== [7/9] Tao Route 53 Hosted Zone + Alias Record ===" -ForegroundColor Cyan
$HzJson = Invoke-Aws @("route53","create-hosted-zone","--name",$DomainName,"--caller-reference","$Project-$Suffix-$(Get-Date -Format 'HHmmss')","--output","json") | ConvertFrom-Json
$HzId   = $HzJson.HostedZone.Id -replace "^/hostedzone/",""
$Ns1    = $HzJson.DelegationSet.NameServers[0]
$R53Obj = @{ Changes=@(@{ Action="UPSERT"; ResourceRecordSet=@{ Name=$DomainName; Type="A"; AliasTarget=@{ HostedZoneId=$AlbPubZone; DNSName=$AlbPubDns; EvaluateTargetHealth=$true } } }) }
Write-Utf8NoBom "$TmpDir\r53.json" ($R53Obj | ConvertTo-Json -Depth 6)
Invoke-Aws @("route53","change-resource-record-sets","--hosted-zone-id",$HzId,"--change-batch","file://$TmpDir\r53.json") | Out-Null

Write-Host "=== [8/9] Tao CloudWatch Alarms ===" -ForegroundColor Cyan
$AlbFull = ($AlbPubArn -split "loadbalancer/")[1]
$TgFull  = ($TgFeArn   -split ":targetgroup/")[1]
Invoke-Aws @("cloudwatch","put-metric-alarm","--alarm-name","$Project-fe-high-cpu-$Suffix","--namespace","AWS/EC2","--metric-name","CPUUtilization","--dimensions","Name=AutoScalingGroupName,Value=$AsgFeName","--statistic","Average","--period","60","--evaluation-periods","2","--threshold","70","--comparison-operator","GreaterThanThreshold") | Out-Null
Invoke-Aws @("cloudwatch","put-metric-alarm","--alarm-name","$Project-be-high-cpu-$Suffix","--namespace","AWS/EC2","--metric-name","CPUUtilization","--dimensions","Name=AutoScalingGroupName,Value=$AsgBeName","--statistic","Average","--period","60","--evaluation-periods","2","--threshold","70","--comparison-operator","GreaterThanThreshold") | Out-Null
Invoke-Aws @("cloudwatch","put-metric-alarm","--alarm-name","$Project-alb-unhealthy-$Suffix","--namespace","AWS/ApplicationELB","--metric-name","UnHealthyHostCount","--dimensions","Name=TargetGroup,Value=targetgroup/$TgFull","Name=LoadBalancer,Value=$AlbFull","--statistic","Average","--period","60","--evaluation-periods","1","--threshold","0","--comparison-operator","GreaterThanThreshold") | Out-Null

Write-Host "=== [9/9] CAU 2: Tao 2 VPC chi nhanh (Ca Mau & Dong Nam) + VPC Peering ===" -ForegroundColor Cyan
function New-Branch([string]$Short,[string]$VpcCidr,[string]$SubCidr) {
    $v   = Invoke-Aws @("ec2","create-vpc","--cidr-block",$VpcCidr,"--query","Vpc.VpcId","--output","text")
    Invoke-Aws @("ec2","modify-vpc-attribute","--vpc-id",$v,"--enable-dns-support","Value=true") | Out-Null
    Invoke-Aws @("ec2","modify-vpc-attribute","--vpc-id",$v,"--enable-dns-hostnames","Value=true") | Out-Null
    Invoke-Aws @("ec2","create-tags","--resources",$v,"--tags","Key=Name,Value=$Project-vpc-$Short") | Out-Null
    $sub = New-Sub $v $SubCidr $Az1 "$Project-sub-$Short" $true
    $igw = Invoke-Aws @("ec2","create-internet-gateway","--query","InternetGateway.InternetGatewayId","--output","text")
    Invoke-Aws @("ec2","attach-internet-gateway","--vpc-id",$v,"--internet-gateway-id",$igw) | Out-Null
    $rt  = Invoke-Aws @("ec2","create-route-table","--vpc-id",$v,"--query","RouteTable.RouteTableId","--output","text")
    Invoke-Aws @("ec2","create-route","--route-table-id",$rt,"--destination-cidr-block","0.0.0.0/0","--gateway-id",$igw) | Out-Null
    Invoke-Aws @("ec2","associate-route-table","--route-table-id",$rt,"--subnet-id",$sub) | Out-Null
    $sg  = New-Sg $v "$Project-sg-$Short-$Suffix" "Branch $Short"
    Invoke-Aws @("ec2","authorize-security-group-ingress","--group-id",$sg,"--protocol","tcp","--port","22","--cidr","0.0.0.0/0") | Out-Null
    $ec2 = Invoke-Aws @("ec2","run-instances","--image-id",$AmiId,"--instance-type","t3.micro","--subnet-id",$sub,"--security-group-ids",$sg,"--iam-instance-profile","Name=$Ec2ProfileName","--tag-specifications","ResourceType=instance,Tags=[{Key=Name,Value=$Project-ec2-$Short}]","--query","Instances[0].InstanceId","--output","text")
    $pcx = Invoke-Aws @("ec2","create-vpc-peering-connection","--vpc-id",$v,"--peer-vpc-id",$VpcId,"--query","VpcPeeringConnection.VpcPeeringConnectionId","--output","text")
    Invoke-Aws @("ec2","accept-vpc-peering-connection","--vpc-peering-connection-id",$pcx) | Out-Null
    Invoke-Aws @("ec2","create-tags","--resources",$pcx,"--tags","Key=Name,Value=$Project-pcx-$Short-to-main") | Out-Null
    Invoke-Aws @("ec2","create-route","--route-table-id",$rt,"--destination-cidr-block","10.0.0.0/16","--vpc-peering-connection-id",$pcx) | Out-Null
    Invoke-Aws @("ec2","create-route","--route-table-id",$RtPriv,"--destination-cidr-block",$VpcCidr,"--vpc-peering-connection-id",$pcx) | Out-Null
    Invoke-Aws @("ec2","authorize-security-group-ingress","--group-id",$SgFe,"--protocol","tcp","--port","80","--cidr",$VpcCidr) | Out-Null
    return @{ Ec2=$ec2; Pcx=$pcx; Vpc=$v }
}
$CaMau   = New-Branch "camau"   "10.1.0.0/16" "10.1.1.0/24"
$DongNam = New-Branch "dongnam" "10.2.0.0/16" "10.2.1.0/24"

Start-Sleep -Seconds 20
$FeIp = Invoke-Aws @("ec2","describe-instances","--filters","Name=vpc-id,Values=$VpcId","Name=tag:Name,Values=$Project-frontend-ec2","Name=instance-state-name,Values=pending,running","--query","Reservations[0].Instances[0].PrivateIpAddress","--output","text")

Write-Host "`n============================================================" -ForegroundColor Green
Write-Host " HOAN THANH TOAN BO DE 01 (CAU 1 + CAU 2)!" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
Write-Host "Public ALB URL   : http://$AlbPubDns"
Write-Host "Route 53         : nslookup $DomainName $Ns1"
Write-Host "Frontend Priv IP : $FeIp"
Write-Host "EC2 Ca Mau       : $($CaMau.Ec2)   | Peering: $($CaMau.Pcx)"
Write-Host "EC2 Dong Nam     : $($DongNam.Ec2) | Peering: $($DongNam.Pcx)"
Write-Host "`nLenh dan vao EC2 Ca Mau & EC2 Dong Nam (qua EC2 Instance Connect) de chup 2.3 & 2.4:" -ForegroundColor Yellow
Write-Host "hostname && hostname -I && curl -i http://$FeIp/ | head -n 15 && curl -s http://$FeIp/api/todos ; echo ''"
}
