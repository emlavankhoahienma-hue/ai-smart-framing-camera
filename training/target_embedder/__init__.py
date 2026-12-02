"""Production H100 training & CoreML export pipeline for RobustTargetEmbedder.

Strictly implements the exact iOS NeuralTargetTracker.swift runtime contract:
  - Bundle resource: RobustTargetEmbedder.mlmodelc
  - Metadata key:    tracking_schema == "rgb128_imagenet_in_graph_l2_128_v1"
  - Input:           image (1x3x128x128 RGB [0, 1], ImageNet normalized inside graph)
  - Output:          embedding (1x128 L2-normalized unit vector)
  - Runtime ROI:     fixed 0.16 x 0.16 normalized frame crop scaled via .scaleFill
  - Runtime gates:   strict verify >= 0.75 (VisionFramingEngine.swift:1217),
                     adaptive EMA anchor >= 0.60 (NeuralTargetTracker.swift:60)
"""
from __future__ import annotations

TRACKING_SCHEMA = "rgb128_imagenet_in_graph_l2_128_v1"
INPUT_SIZE = 128
EMBEDDING_DIM = 128
IOS_ROI_SIZE = 0.16
IOS_STRICT_THRESHOLD = 0.75
IOS_ADAPTIVE_ANCHOR_THRESHOLD = 0.60
IOS_SCORE0_FLOOR = 0.40
IMAGENET_MEAN = (0.485, 0.456, 0.406)
IMAGENET_STD = (0.229, 0.224, 0.225)
