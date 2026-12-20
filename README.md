# INF1003 - De 01 (EC2 3-Tier + Cau 2)

## Cach chay tren AWS Web (EC2 Instance Connect - khong can AWS CLI tren may)
1. Nen \ackend\, \rontend\, \db\ thanh \source.zip\ -> upload len 1 S3 Bucket moi (vd: \du-src-123\).
2. Tao 1 EC2 tam (Amazon Linux 2023, \	3.micro\, gan \LabInstanceProfile\ neu dung AWS Academy) -> **Connect -> EC2 Instance Connect**.
3. Chay 1 dong duy nhat:
\\\ash
git clone https://github.com/24050036-svg/Bai1.git && cd Bai1 && bash run-cloud.sh bdu-src-123 ap-southeast-1
\\\
*(Doi \p-southeast-1\ thanh \us-east-1\ neu lab dung \us-east-1\.)*

Xem checklist chup minh chung trong file \HUONG-DAN-THI.md\.