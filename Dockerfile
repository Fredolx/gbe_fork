FROM docker.io/library/archlinux:latest

RUN pacman -Syu --noconfirm --needed \
      base-devel sudo git clang lld make cmake extra-cmake-modules python \
      wine wine-mono msitools ca-certificates libwbclient 7zip \
    && pacman -Scc --noconfirm

# makepkg refuses to run as root
RUN useradd -m builder \
    && echo "builder ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/builder

USER builder
RUN git clone --depth 1 https://aur.archlinux.org/msvc-wine-git.git /tmp/msvc-wine-git \
    && cd /tmp/msvc-wine-git \
    && makepkg -si --noconfirm \
    && rm -rf /tmp/msvc-wine-git

USER root
WORKDIR /src
