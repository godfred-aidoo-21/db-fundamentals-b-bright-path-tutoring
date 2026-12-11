package com.brightpath.model;

/** Values for a new guardian; at least one contact method is required. */
public record GuardianInput(String fullName, String phone, String email, boolean active) { }
