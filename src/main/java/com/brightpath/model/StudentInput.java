package com.brightpath.model;

/** Values for a new student; the database assigns its identity. */
public record StudentInput(String fullName, boolean active) { }
