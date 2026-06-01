#!/bin/bash
# ============================================================
# AWS EC2 - RedHat with Apache Tomcat & Apache Web Server
# Version 2 - Includes PPK key generation
# Run this script in AWS CloudShell
# ============================================================

# --------------------
# Step 1: Install PuTTY tools (for PPK conversion)
# --------------------
echo "Installing PuTTY tools..."
sudo yum install -y putty -q
echo "PuTTY tools installed."

# --------------------
# Step 2: Delete old key pair if exists, then create new one
# --------------------
echo "Setting up key pair..."
aws ec2 delete-key-pair --key-name MyRedHatKey 2>/dev/null
echo "Old key pair removed (if existed)."

# Create new PEM key
aws ec2 create-key-pair \
  --key-name MyRedHatKey \
  --query 'KeyMaterial' \
  --output text > ~/MyRedHatKey.pem

chmod 400 ~/MyRedHatKey.pem
echo "PEM key created: ~/MyRedHatKey.pem"

# Convert PEM to PPK
puttygen ~/MyRedHatKey.pem -o ~/MyRedHatKey.ppk
echo "PPK key created: ~/MyRedHatKey.ppk"

# --------------------
# Step 3: Create Security Group
# --------------------
echo "Creating security group..."

# Delete old one if exists
OLD_SG=$(aws ec2 describe-security-groups \
  --group-names RedHatSG \
  --query 'SecurityGroups[0].GroupId' \
  --output text 2>/dev/null)

if [ "$OLD_SG" != "None" ] && [ -n "$OLD_SG" ]; then
  aws ec2 delete-security-group --group-id $OLD_SG 2>/dev/null
  echo "Old security group removed."
fi

# Create new security group
SG_ID=$(aws ec2 create-security-group \
  --group-name RedHatSG \
  --description "Security group for RedHat with Tomcat and Apache" \
  --query 'GroupId' \
  --output text)

# Allow SSH (port 22)
aws ec2 authorize-security-group-ingress \
  --group-id $SG_ID \
  --protocol tcp --port 22 --cidr 0.0.0.0/0

# Allow HTTP (port 80)
aws ec2 authorize-security-group-ingress \
  --group-id $SG_ID \
  --protocol tcp --port 80 --cidr 0.0.0.0/0

# Allow Tomcat (port 8080)
aws ec2 authorize-security-group-ingress \
  --group-id $SG_ID \
  --protocol tcp --port 8080 --cidr 0.0.0.0/0

echo "Security group created: RedHatSG ($SG_ID)"

# --------------------
# Step 4: Create User Data Script
# --------------------
echo "Creating user data script..."
cat > ~/userdata.sh << 'EOF'
#!/bin/bash
# Update system
yum update -y

# Install Apache Web Server
yum install -y httpd
systemctl start httpd
systemctl enable httpd

# Install Java (required for Tomcat)
yum install -y java-11-openjdk

# Install Tomcat
useradd -m -U -d /opt/tomcat -s /bin/false tomcat
cd /tmp
wget https://dlcdn.apache.org/tomcat/tomcat-10/v10.1.20/bin/apache-tomcat-10.1.20.tar.gz
tar -xf apache-tomcat-10.1.20.tar.gz
mv apache-tomcat-10.1.20 /opt/tomcat/latest
chown -R tomcat: /opt/tomcat
chmod +x /opt/tomcat/latest/bin/*.sh

# Create Tomcat systemd service
cat > /etc/systemd/system/tomcat.service << 'TOMCAT'
[Unit]
Description=Tomcat 10
After=network.target

[Service]
Type=forking
User=tomcat
Group=tomcat
Environment="JAVA_HOME=/usr/lib/jvm/java-11-openjdk"
Environment="CATALINA_HOME=/opt/tomcat/latest"
ExecStart=/opt/tomcat/latest/bin/startup.sh
ExecStop=/opt/tomcat/latest/bin/shutdown.sh
Restart=on-failure

[Install]
WantedBy=multi-user.target
TOMCAT

systemctl daemon-reload
systemctl start tomcat
systemctl enable tomcat
EOF

echo "User data script created."

# --------------------
# Step 5: Get Latest RHEL 9 AMI ID
# --------------------
echo "Fetching latest RHEL 9 AMI ID..."
AMI_ID=$(aws ec2 describe-images \
  --owners 309956199498 \
  --filters "Name=name,Values=RHEL-9*" \
             "Name=architecture,Values=x86_64" \
             "Name=state,Values=available" \
  --query 'sort_by(Images, &CreationDate)[-1].ImageId' \
  --output text)

echo "AMI ID: $AMI_ID"

# --------------------
# Step 6: Launch the EC2 Instance
# --------------------
echo "Launching EC2 instance..."
INSTANCE_ID=$(aws ec2 run-instances \
  --image-id $AMI_ID \
  --instance-type t2.micro \
  --key-name MyRedHatKey \
  --security-group-ids $SG_ID \
  --user-data file://~/userdata.sh \
  --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=RedHat-Tomcat-Apache}]' \
  --count 1 \
  --query 'Instances[0].InstanceId' \
  --output text)

echo "Instance ID: $INSTANCE_ID"
echo "Waiting 30 seconds for instance to start..."
sleep 30

# --------------------
# Step 7: Get Public IP
# --------------------
echo "Fetching public IP address..."
PUBLIC_IP=$(aws ec2 describe-instances \
  --instance-ids $INSTANCE_ID \
  --query 'Reservations[*].Instances[*].PublicIpAddress' \
  --output text)

# --------------------
# Step 8: Auto-download PPK using encoded URL
# --------------------
echo "Preparing PPK file for download..."
PPK_CONTENT=$(base64 ~/MyRedHatKey.ppk)

cat > ~/download_key.html << HTMLEOF
<!DOCTYPE html>
<html>
<head><title>Download PPK Key</title></head>
<body>
<h2>Click below to download your PPK key</h2>
<a id="dl"></a>
<script>
  const b64 = "$PPK_CONTENT";
  const binary = atob(b64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  const blob = new Blob([bytes], {type: 'application/octet-stream'});
  const url = URL.createObjectURL(blob);
  const a = document.getElementById('dl');
  a.href = url;
  a.download = 'MyRedHatKey.ppk';
  a.textContent = 'Download MyRedHatKey.ppk';
  a.click();
</script>
</body>
</html>
HTMLEOF

echo "============================================================"
echo "✅ Setup Complete!"
echo ""
echo "📌 Instance ID : $INSTANCE_ID"
echo "🌐 Public IP   : $PUBLIC_IP"
echo ""
echo "🔗 Apache Web Server : http://$PUBLIC_IP"
echo "🔗 Apache Tomcat     : http://$PUBLIC_IP:8080"
echo ""
echo "🔑 PPK Key Location  : ~/MyRedHatKey.ppk"
echo ""
echo "📥 TO DOWNLOAD YOUR PPK FILE, RUN THIS COMMAND:"
echo "------------------------------------------------------------"
echo "   cloudshell download-file ~/MyRedHatKey.ppk"
echo "------------------------------------------------------------"
echo ""
echo "⚠️  Note: Wait 3-5 minutes for all services to start."
echo "============================================================"
