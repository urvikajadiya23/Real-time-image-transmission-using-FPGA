# Real-Time FPGA-Based Image Transmission Using Laser Communication

## Overview

This project implements a real-time image capture and transmission system using a Basys 3 FPGA development board (Artix-7).

An OV7670 camera captures an image, which is processed and stored in FPGA block RAM before being transmitted through a laser-based optical communication link. A photodiode receiver recovers the transmitted data, and a Python program reconstructs the received image on a PC.

## Hardware Components

- Basys 3 FPGA (Artix-7)
- OV7670 camera module
- Laser transmitter
- Photodiode receiver
- PC for image reconstruction

## Technologies Used

- Verilog HDL
- Xilinx Vivado
- FPGA Block RAM
- UART communication
- Python

## System Architecture

1. Camera configuration through SCCB.
2. Image acquisition using OV7670.
3. RGB565 to RGB332 conversion.
4. Image storage in block RAM.
5. Packet generation with synchronisation and CRC-16.
6. UART-based laser transmission.
7. Photodiode-based optical reception.
8. Python-based image reconstruction.

## Results

- Successfully captured colour images using OV7670.
- Implemented an 80 × 60 RGB332 image frame.
- Achieved image transmission at 9600 baud.
- Transmitted an image in approximately 5 seconds.
- Implemented row-wise CRC-16 error detection.
- Verified the digital processing chain using internal loopback.

## Repository Structure

- `rtl/` – Verilog source files
- `constraints/` – FPGA pin constraints
- `python/` – Image reconstruction software
- `simulation/` – Testbenches
- `docs/` – Architecture and results

## Future Work

- **Drone-Based Aerial Surveillance:** Extend the FPGA-based optical communication system to a drone platform for capturing aerial images of traffic junctions and transmitting them to a ground station through a laser communication link.
- **Adaptive Traffic Monitoring:** Integrate the existing OpenCV-based adaptive traffic light system with aerial image acquisition to enable intelligent traffic monitoring.
- **Improved Communication Range and Reliability:** Enhance laser alignment, photodiode sensitivity and receiver robustness under varying environmental conditions.
- **Higher Data Transmission Rate:** Optimise the communication protocol and FPGA processing pipeline to support faster image transmission and potentially real-time video streaming.

## Acknowledgements

Project developed at The LNM Institute of Information Technology, Jaipur.
