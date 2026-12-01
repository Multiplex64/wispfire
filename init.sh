#!/bin/sh

if ! command -v git >/dev/null 2>&1; then
    echo "Git is not installed. Install it first!"
    exit 1
fi

# Check if git user.name is set; if empty, prompt and set it globally
if [ -z "$(git config user.name)" ]; then
    printf "Git user.name is not set. Enter your Github username: "
    read -r git_name
    if [ -n "$git_name" ]; then
        git config --global user.name "$git_name"
    else
        printf "Error: Name cannot be empty.\n" >&2
        exit 1
    fi
fi

# Check if git user.email is set; if empty, prompt and set it globally
if [ -z "$(git config user.email)" ]; then
    printf "Git user.email is not set. Enter your Github email: "
    read -r git_email
    if [ -n "$git_email" ]; then
        git config --global user.email "$git_email"
    else
        printf "Error: Email cannot be empty.\n" >&2
        exit 1
    fi
fi

alias a='./update.sh'