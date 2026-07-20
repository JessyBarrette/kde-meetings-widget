cmake_minimum_required(VERSION 3.16)
project(meetings-fetch)
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_AUTOMOC ON)
find_package(ECM REQUIRED NO_MODULE)
set(CMAKE_MODULE_PATH ${ECM_MODULE_PATH})
find_package(Qt6 REQUIRED COMPONENTS Core Gui)
find_package(KF6CalendarCore REQUIRED)
find_package(KPim6Akonadi REQUIRED)
find_package(KPim6AkonadiCalendar REQUIRED)
add_executable(meetings-fetch main.cpp)
target_link_libraries(meetings-fetch
    Qt6::Core Qt6::Gui
    KF6::CalendarCore
    KPim6::AkonadiCore
    KPim6::AkonadiCalendar
)
