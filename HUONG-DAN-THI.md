# Hướng dẫn thi thực hành INF1003 – CLO3 (Đề 01 & Đề 02)

Bộ script trong thư mục `exam-scripts` tự động hóa toàn bộ **Câu 1 (Đề 01 EC2 hoặc Đề 02 ECS)** và **Câu 2 (Kết nối 2 chi nhánh Cà Mau & Đông Nam)** bằng AWS CLI trên Windows PowerShell.

- **Không hardcode** Account ID, AMI ID, Bucket hay VPC ID → chạy được trên mọi máy Windows và mọi tài khoản AWS (kể cả **AWS Academy Learner Lab** dùng `LabRole` lẫn tài khoản AWS thường).
- Tổng thời gian chạy tự động: **~10–12 phút** (còn ~48 phút để kiểm thử, chụp ảnh và nộp file).

---

## 1. Chuẩn bị khi vừa ngồi vào máy thi

1. Copy thư mục `exam-scripts` lên máy thi (USB / Drive / Git).
2. Giải nén mã nguồn giảng viên phát kèm đề (có các thư mục `backend/`, `frontend/`, `db/`).
3. Mở **PowerShell** và đăng nhập tài khoản AWS thi:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
aws configure
# Nhập Access Key ID, Secret Access Key, Region: ap-southeast-1, Output: json
# (Nếu dùng AWS Academy Learner Lab thì thêm: aws configure set aws_session_token "<SESSION_TOKEN>")
aws sts get-caller-identity
```

> **Nếu bốc trúng Đề 02 (ECS):** nhớ mở **Docker Desktop** trước khi chạy bước 2.

---

## 2. Dán lệnh chạy toàn bộ bài thi

Mở PowerShell tại **thư mục chứa mã nguồn giảng viên phát** (thư mục có `backend/`, `frontend/`, `db/`), giả sử bạn copy `exam-scripts` vào `C:\exam-scripts`:

### Bước 1 – Tạo hạ tầng chung (VPC chính, Subnets, IGW, NAT, SG, IAM, S3, RDS)
```powershell
C:\exam-scripts\00-common-vpc-rds-s3.ps1 -Region ap-southeast-1 -DomainName tuyensinh.bdu-exam.vn
```
*(Chạy ~2 phút; RDS sẽ tự khởi tạo ngầm trong lúc đó.)*

### Bước 2 – Chạy theo mã đề bạn bốc được
- **Nếu đề là ĐỀ 01 (EC2 – EC2 – RDS MySQL):**
```powershell
C:\exam-scripts\01-de01-ec2.ps1
```
- **Nếu đề là ĐỀ 02 (ECS – ECS – RDS MySQL):**
```powershell
C:\exam-scripts\02-de02-ecs.ps1
```
*(Chạy ~5–6 phút vì đợi RDS `available`, sau đó tạo ALB, Launch Template/ECS, Auto Scaling, Route 53, CloudWatch Alarms và tự import `db/init.sql`.)*

### Bước 3 – Chạy Câu 2 (2 chi nhánh Phân hiệu Cà Mau & Cơ sở Đông Nam)
```powershell
C:\exam-scripts\03-cau2-branches.ps1
```
*(Chạy ~1 phút: tạo 2 VPC `10.1.0.0/16` và `10.2.0.0/16`, 2 EC2 kiểm thử, VPC Peering 2 chiều, mở SG Frontend, và in sẵn lệnh `curl` với Private IP của Frontend.)*

---

## 3. Lưu ý nếu mã nguồn hôm thi khác nhẹ với mã nguồn mẫu

- **Tên DB khác `todo_db`:** truyền thêm `-DbName <ten_db>` ở Bước 1.
- **Port Backend khác `8000` hoặc đường dẫn health check khác `/api/health`:** mở nhanh `backend/main.py` (hoặc `Dockerfile`) kiểm tra trước khi chạy Bước 2; nếu khác, tìm và sửa `8000` / `/api/health` trong `01-de01-ec2.ps1` hoặc `02-de02-ecs.ps1`.
- **Truy cập bằng tên miền Route 53 (Mục 1.5) khi không mua domain thật:**
  1. Chụp màn hình **Route 53 → Hosted Zones → bản ghi A Alias** trỏ về Public ALB.
  2. Chạy `nslookup tuyensinh.bdu-exam.vn <NS-server-cua-Route53>` (script in sẵn) để chứng minh Route 53 phân giải đúng.
  3. Để mở trình duyệt gõ `http://tuyensinh.bdu-exam.vn` (nếu cần ảnh trình duyệt hiện tên miền): lấy 1 IP của Public ALB bằng `nslookup <ALB-DNS>`, thêm dòng `<IP-ALB> tuyensinh.bdu-exam.vn` vào `C:\Windows\System32\drivers\etc\hosts` (mở Notepad bằng Run as Administrator) rồi truy cập `http://tuyensinh.bdu-exam.vn`.

---

## 4. Checklist chụp minh chứng theo từng mục điểm

Đặt tên file nộp Google Classroom:
- Đề 01: `INF1003_27TH01_MSSV_HoTen_De01.pdf` (hoặc `.docx`)
- Đề 02: `INF1003_27TH01_MSSV_HoTen_De02.pdf` (hoặc `.docx`)

Ghi **Họ tên, MSSV, Lớp, Mã đề** ở đầu tệp, sau đó chèn ảnh theo đúng thứ tự:

| Mục | Ảnh cần chụp |
|---|---|
| **Hạ tầng** | VPC Resource Map (VPC chính, 2 AZ, Public/Private Subnets, IGW, NAT GW), Security Groups 3 tầng. |
| **1.1** | **Đề 01:** Launch Templates (Frontend, Backend) + danh sách EC2 đang chạy trong Private Subnets.<br>**Đề 02:** ECR Repositories (2 images) + ECS Cluster, Task Definitions và Services (Frontend, Backend) trong Private Subnets. |
| **1.2** | 2 ALB (Public & Internal), Listeners, Target Groups và cấu hình Health Check (`/` và `/api/health`). |
| **1.3** | Auto Scaling Group (Đề 01) hoặc ECS Service Auto Scaling (Đề 02) thể hiện Min=2, Desired=2, Max=4 và Target Tracking Policy (CPU 50%). |
| **1.4** | RDS MySQL (Available, Private) + S3 Bucket (có ảnh vừa upload trong `anh/`) + màn hình web thêm hồ sơ kèm ảnh minh chứng và tải lại trang thấy dữ liệu vẫn còn. |
| **1.5** | Route 53 Hosted Zone + bản ghi A Alias trỏ Public ALB + kết quả `nslookup` / truy cập ứng dụng bằng tên miền. |
| **1.6** | CloudWatch Alarms (CPU & UnHealthyHostCount). **Đề 02 chụp thêm:** CloudWatch Logs (`/ecs/bdu-tuyensinh-backend-...`, `/ecs/bdu-tuyensinh-frontend-...`). |
| **1.7** | Màn hình web tra cứu hồ sơ qua Frontend + Target Groups trạng thái **Healthy** + số instance/task đang chạy + Scaling Policy 2 tầng. |
| **2.1** | VPC Peering Connections (2 kết nối `Active` từ Cà Mau & Đông Nam tới VPC Chính) + bảng 3 VPC không trùng CIDR (`10.0.0.0/16`, `10.1.0.0/16`, `10.2.0.0/16`). |
| **2.2** | Route Tables 2 chiều (Main Private RT có route đi `10.1.0.0/16` & `10.2.0.0/16`; 2 RT chi nhánh có route đi `10.0.0.0/16`) + Inbound rules của `sg-fe` mở port 80 cho 2 dải chi nhánh. |
| **2.3** | Terminal trên **EC2 Phân hiệu Cà Mau** chạy đoạn lệnh kiểm thử (hiện rõ `hostname -I` là `10.1.1.x`, đích `10.0.11.x` / `10.0.12.x`, trả về `HTTP/1.1 200 OK` + JSON dữ liệu từ `/api/todos`). |
| **2.4** | Terminal trên **EC2 Cơ sở Đông Nam** chạy đoạn lệnh kiểm thử tương tự (hiện rõ `hostname -I` là `10.2.1.x`, đích Private IP Frontend, trả về `HTTP/1.1 200 OK` + JSON dữ liệu). |

---

## 5. Dọn dẹp sau khi luyện tập (nếu chạy thử trước ở nhà)
```powershell
C:\exam-scripts\99-cleanup.ps1
```
