// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

#include "Common.h"
#include <aclapi.h>
#include <sddl.h>
#include <algorithm>
#include <memory>

namespace {
struct Handle {
    HANDLE value;
    explicit Handle(HANDLE h) : value(h) {}
    Handle(const Handle &) = delete;
    ~Handle() { if (*this) CloseHandle(value); }
    explicit operator bool() const { return value && value != INVALID_HANDLE_VALUE; }
};

using Descriptor = std::unique_ptr<void, decltype(&LocalFree)>;

/// Uprawnienia tylko dla bieżącego użytkownika, bez dziedziczenia z katalogu nadrzędnego.
Descriptor privateDescriptor() {
    Descriptor none(nullptr, &LocalFree);
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return none;
    Handle owned(token);
    DWORD size = 0;
    GetTokenInformation(token, TokenUser, nullptr, 0, &size);
    std::vector<BYTE> user(size);
    if (!size || !GetTokenInformation(token, TokenUser, user.data(), size, &size)) return none;
    LPWSTR sid = nullptr;
    if (!ConvertSidToStringSidW(reinterpret_cast<TOKEN_USER *>(user.data())->User.Sid, &sid)) return none;
    const std::wstring rules = L"D:P(A;OICI;FA;;;" + std::wstring(sid) + L")";
    LocalFree(sid);
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(rules.c_str(), SDDL_REVISION_1, &descriptor, nullptr)) return none;
    return Descriptor(descriptor, &LocalFree);
}

void createParents(const std::wstring &path) {
    for (size_t at = path.find(L'\\', path.size() > 2 && path[1] == L':' ? 3 : 2); at != std::wstring::npos; at = path.find(L'\\', at + 1))
        CreateDirectoryW(path.substr(0, at).c_str(), nullptr);
}

bool identity(const std::wstring &path, BY_HANDLE_FILE_INFORMATION &info) {
    Handle file(CreateFileW(path.c_str(), 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, nullptr, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, nullptr));
    return file && GetFileInformationByHandle(file.value, &info);
}
}

std::wstring wideText(const char *text) {
    const int size = MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0);
    std::wstring wide(size > 0 ? size_t(size) : 1, L'\0');
    if (size > 0) MultiByteToWideChar(CP_UTF8, 0, text, -1, wide.data(), size);
    wide.pop_back();
    return wide;
}

std::wstring nativePath(const char *path) {
    std::wstring wide = wideText(path);
    std::replace(wide.begin(), wide.end(), L'/', L'\\');
    if (wide.size() > 2 && wide[0] == L'\\' && wide[2] == L':') wide.erase(0, 1);
    while (wide.size() > 3 && wide.back() == L'\\') wide.pop_back();
    return wide;
}

extern "C" {

int kn_private_directory(const char *path) {
    const std::wstring folder = nativePath(path);
    const Descriptor descriptor = privateDescriptor();
    if (!descriptor) return KN_WRITING;
    createParents(folder);
    SECURITY_ATTRIBUTES attributes = {sizeof attributes, descriptor.get(), FALSE};
    if (CreateDirectoryW(folder.c_str(), &attributes)) return KN_OK;
    if (GetLastError() != ERROR_ALREADY_EXISTS) return KN_WRITING;
    const DWORD kind = GetFileAttributesW(folder.c_str());
    // Dowiązanie podstawione w miejscu katalogu prowadziłoby poza folder programu.
    if (kind == INVALID_FILE_ATTRIBUTES || !(kind & FILE_ATTRIBUTE_DIRECTORY) || (kind & FILE_ATTRIBUTE_REPARSE_POINT)) return KN_WRITING;
    return SetFileSecurityW(folder.c_str(), DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION, descriptor.get()) ? KN_OK : KN_WRITING;
}

uint64_t kn_process_start(uint32_t process) {
    Handle handle(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | SYNCHRONIZE, FALSE, process));
    FILETIME created, ended, kernel, user;
    if (!handle || WaitForSingleObject(handle.value, 0) == WAIT_OBJECT_0 || !GetProcessTimes(handle.value, &created, &ended, &kernel, &user)) return 0;
    return uint64_t(created.dwHighDateTime) << 32 | created.dwLowDateTime;
}

uint32_t kn_process_id(void) { return GetCurrentProcessId(); }

int64_t kn_free_space(const char *folder) {
    ULARGE_INTEGER available;
    return GetDiskFreeSpaceExW(nativePath(folder).c_str(), &available, nullptr, nullptr) ? int64_t(available.QuadPart) : -1;
}

int kn_same_file(const char *a, const char *b) {
    const std::wstring first = nativePath(a), second = nativePath(b);
    if (CompareStringOrdinal(first.c_str(), -1, second.c_str(), -1, TRUE) == CSTR_EQUAL) return 1;
    BY_HANDLE_FILE_INFORMATION x, y;
    return identity(first, x) && identity(second, y) && x.dwVolumeSerialNumber == y.dwVolumeSerialNumber
        && x.nFileIndexHigh == y.nFileIndexHigh && x.nFileIndexLow == y.nFileIndexLow;
}

int kn_folder_writable(const char *folder) {
    const std::wstring probe = nativePath(folder) + L"\\.keel-" + std::to_wstring(GetCurrentProcessId()) + L"-" + std::to_wstring(GetTickCount64());
    Handle file(CreateFileW(probe.c_str(), GENERIC_WRITE | DELETE, 0, nullptr, CREATE_NEW, FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE, nullptr));
    return bool(file);
}

int kn_deliver(const char *file, const char *destination) {
    const std::wstring target = nativePath(destination);
    // Bez MOVEFILE_REPLACE_EXISTING istniejący plik nigdy nie zostanie nadpisany.
    if (!MoveFileExW(nativePath(file).c_str(), target.c_str(), MOVEFILE_COPY_ALLOWED | MOVEFILE_WRITE_THROUGH)) return KN_WRITING;
    ACL empty;
    if (InitializeAcl(&empty, sizeof empty, ACL_REVISION))
        SetNamedSecurityInfoW(const_cast<LPWSTR>(target.c_str()), SE_FILE_OBJECT, DACL_SECURITY_INFORMATION | UNPROTECTED_DACL_SECURITY_INFORMATION,
                              nullptr, nullptr, &empty, nullptr);
    return KN_OK;
}

}
