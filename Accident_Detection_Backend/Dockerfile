# Stage 1: Build & publish .NET 10 Web API
FROM mcr.microsoft.com/dotnet/sdk:10.0 AS build
WORKDIR /src

# Restore NuGet dependencies first for better Docker layer caching
COPY Accident_Detection_Backend.csproj ./
RUN dotnet restore Accident_Detection_Backend.csproj

# Copy source code and publish in Release mode
COPY . ./
RUN dotnet publish Accident_Detection_Backend.csproj -c Release -o /app/publish /p:UseAppHost=false

# Stage 2: Minimal ASP.NET Core 10 runtime image
FROM mcr.microsoft.com/dotnet/aspnet:10.0 AS final
WORKDIR /app

ENV ASPNETCORE_ENVIRONMENT=Production
ENV PORT=10000
EXPOSE 10000

COPY --from=build /app/publish .
ENTRYPOINT ["dotnet", "Accident_Detection_Backend.dll"]
